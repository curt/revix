defmodule Revix.Federation.SignatureVerifier do
  @moduledoc """
  Verifies an inbound request's signature and names the actor whose document
  claims the signing key, refetching that actor once when the key has rotated.
  """

  @behaviour HTTPSignatures.Adapter

  require Logger

  alias Revix.Federation
  alias Revix.Federation.Actors
  alias Revix.Federation.Origin
  alias Revix.People.Person

  @doc """
  `{:ok, actor_uri}` when `conn`'s signature is valid for a key its actor
  claims, else `{:error, :invalid_signature}`. The caller adds the
  `(request-target)` pseudo-header first.
  """
  def verify(conn) do
    case extract_key_id(conn) do
      key_id when is_binary(key_id) ->
        conn |> verify_key(key_id, []) |> retry_refreshed(conn, key_id)

      _ ->
        {:error, :invalid_signature}
    end
  end

  defp retry_refreshed({:ok, _uri} = ok, _conn, _key_id), do: ok

  defp retry_refreshed({:error, _}, conn, key_id),
    do: verify_key(conn, key_id, force_refresh: true)

  defp verify_key(conn, key_id, opts) do
    with {:ok, person} <- key_owner(key_id, opts),
         {:ok, key} <- decode_public_key(person.public_key),
         true <- HTTPSignatures.validate_conn(conn, key) do
      {:ok, person.uri}
    else
      err ->
        Logger.debug("Signature by #{key_id} not verified: #{inspect(err)}")
        {:error, :invalid_signature}
    end
  end

  defp key_owner(key_id, opts) do
    with {:ok, owner_uri} <- owner_uri(key_id),
         {:ok, person} <- Actors.get_or_fetch_person_by_uri(owner_uri, opts) do
      claims_key(person, key_id)
    end
  end

  # A fragment key id names its actor; a path one is looked up, or fetched
  # for the `owner` it names.
  defp owner_uri(key_id) do
    case URI.parse(key_id) do
      %URI{fragment: nil} -> key_id |> Actors.get_person_by_public_key_id() |> known_owner(key_id)
      %URI{} -> {:ok, strip_key_fragment(key_id)}
    end
  end

  defp known_owner(%Person{uri: uri}, _key_id), do: {:ok, uri}

  defp known_owner(nil, key_id) do
    with {:ok, document} <- Federation.fetch_actor(key_id) do
      document |> key_document_owner() |> same_host_owner(key_id)
    end
  end

  defp key_document_owner(%{"owner" => owner}) when is_binary(owner), do: owner
  defp key_document_owner(%{"publicKey" => %{"owner" => owner}}) when is_binary(owner), do: owner
  defp key_document_owner(_document), do: nil

  defp same_host_owner(owner, key_id) do
    if Origin.same?(owner, key_id), do: {:ok, owner}, else: {:error, :foreign_key_owner}
  end

  # Rows stored before key ids were kept have none; their fragment keys are
  # trusted as before until the actor is next refreshed.
  defp claims_key(%Person{public_key_id: key_id} = person, key_id), do: {:ok, person}

  defp claims_key(%Person{public_key_id: nil, uri: uri} = person, key_id) do
    if strip_key_fragment(key_id) == uri,
      do: {:ok, person},
      else: {:error, :key_not_claimed}
  end

  defp claims_key(_person, _key_id), do: {:error, :key_not_claimed}

  @impl true
  def fetch_public_key(conn) do
    with key_id when is_binary(key_id) <- extract_key_id(conn),
         actor_uri <- strip_key_fragment(key_id),
         {:ok, person} <- Actors.get_or_fetch_person_by_uri(actor_uri) do
      decode_public_key(person.public_key)
    else
      err ->
        Logger.debug("SignatureVerifier.fetch_public_key failed: #{inspect(err)}")
        {:error, :key_not_found}
    end
  end

  @impl true
  def refetch_public_key(conn) do
    with key_id when is_binary(key_id) <- extract_key_id(conn),
         actor_uri <- strip_key_fragment(key_id),
         {:ok, person} <-
           Actors.get_or_fetch_person_by_uri(actor_uri, force_refresh: true) do
      decode_public_key(person.public_key)
    else
      err ->
        Logger.debug("SignatureVerifier.refetch_public_key failed: #{inspect(err)}")
        {:error, :key_not_found}
    end
  end

  def verified_key_id(conn) do
    case key_actor_uri(conn) do
      nil -> {:error, :no_signature}
      actor_uri -> {:ok, actor_uri}
    end
  end

  @doc """
  The actor URI named by the request's signature keyId, without checking the
  signature. Only for decisions that need no trust, such as dropping blocked
  senders before any key is fetched.
  """
  def key_actor_uri(conn) do
    case extract_key_id(conn) do
      key_id when is_binary(key_id) -> strip_key_fragment(key_id)
      _ -> nil
    end
  end

  defp extract_key_id(conn) do
    headers = Enum.into(conn.req_headers, %{})
    sig_header = headers["signature"] || ""
    parsed = HTTPSignatures.split_signature(sig_header)
    parsed["keyId"]
  end

  defp strip_key_fragment(key_id) do
    case URI.parse(key_id) do
      %URI{fragment: nil} -> key_id
      %URI{} = uri -> URI.to_string(%{uri | fragment: nil})
    end
  end

  defp decode_public_key(nil), do: {:error, :no_public_key}

  defp decode_public_key(pem) when is_binary(pem) do
    case X509.PublicKey.from_pem(pem) do
      {:ok, key} -> {:ok, key}
      _ -> {:error, :invalid_public_key}
    end
  end
end
