defmodule Revix.Federation.RemoteEntries do
  @moduledoc """
  Pulls a remote entry in by URL at the owner's request.

  The URL may be the object's id or a permalink that answers ActivityPub
  requests with the object (or a redirect to it). Only public Notes, Articles
  and Events are stored, along with their author. A fetched entry is marked
  with `fetched_at` so it can be purged later if nobody here interacts with
  it, unless it replies into a conversation already stored here, in which case
  it's kept as if it had been delivered.
  """

  alias Revix.Blocks
  alias Revix.Entries
  alias Revix.Entries.Inbound
  alias Revix.Federation
  alias Revix.Federation.Actors
  alias Revix.Workers.InboundNoteHelpers
  alias Revix.Workers.LocalUriResolver

  @entry_types ~w[Note Article Event]
  @public ["https://www.w3.org/ns/activitystreams#Public", "as:Public", "Public"]

  @doc """
  Returns `{:ok, entry}` for an entry it just stored, `{:existing, entry}`
  when the URL (or the object it names) was already stored here, in which case
  nothing is refetched, or `{:error, reason}`.

  Options: `:now`, the fetch time (defaults to the current time).
  """
  def fetch_entry(input, opts \\ [])

  def fetch_entry(input, opts) when is_binary(input) do
    url = String.trim(input)

    with :ok <- check_url(URI.parse(url)) do
      url
      |> LocalUriResolver.resolve()
      |> Entries.get_entry_by_uri()
      |> stored_or_fetch(url, opts)
    end
  end

  def fetch_entry(_input, _opts), do: {:error, :invalid_url}

  defp check_url(%URI{scheme: scheme, host: host})
       when scheme in ["http", "https"] and is_binary(host) and host != "",
       do: :ok

  defp check_url(_uri), do: {:error, :invalid_url}

  defp stored_or_fetch({:ok, entry}, _url, _opts), do: {:existing, entry}

  defp stored_or_fetch({:error, :not_found}, url, opts) do
    with :ok <- fetchable(url),
         {:ok, object} <- Federation.fetch_object(url),
         :ok <- fetchable(object["id"]) do
      object["id"]
      |> Entries.get_entry_by_uri()
      |> stored_or_import(object, opts)
    end
  end

  # Nothing on this site is fetched over HTTP, and nothing from a blocked
  # actor or domain is fetched at all.
  defp fetchable(url), do: url |> local?() |> fetchable(url)

  defp fetchable(true = _local, _url), do: {:error, :not_found}
  defp fetchable(false, url), do: url |> Blocks.blocked?() |> unblocked()

  defp unblocked(true), do: {:error, :blocked}
  defp unblocked(false), do: :ok

  defp local?(url), do: String.downcase(URI.parse(url).host || "") == Revix.URLs.local_host()

  defp stored_or_import({:ok, entry}, _object, _opts), do: {:existing, entry}

  defp stored_or_import({:error, :not_found}, object, opts) do
    with :ok <- entry_type(object["type"]),
         :ok <- public(object),
         {:ok, author_uri} <- author_uri(object["attributedTo"]),
         {:ok, _author} <- Actors.get_or_fetch_person_by_uri(author_uri) do
      Inbound.import_note(object, author_uri,
        fetched_at: fetched_at(object, opts),
        broadcast_feed: false
      )
    end
  end

  defp entry_type(type) when type in @entry_types, do: :ok
  defp entry_type(_type), do: {:error, :unsupported_type}

  # Addressing isn't stored, so only objects anyone may read are kept.
  defp public(object) do
    (List.wrap(object["to"]) ++ List.wrap(object["cc"]))
    |> Enum.any?(&(&1 in @public))
    |> ok_if_public()
  end

  defp ok_if_public(true), do: :ok
  defp ok_if_public(false), do: {:error, :not_public}

  defp author_uri(uri) when is_binary(uri), do: {:ok, uri}
  defp author_uri(%{"id" => uri}) when is_binary(uri), do: {:ok, uri}
  defp author_uri([first | _]), do: author_uri(first)
  defp author_uri(_attributed_to), do: {:error, :no_author}

  # A reply into a conversation that stays here is kept as if delivered.
  defp fetched_at(object, opts) do
    object
    |> LocalUriResolver.normalize_note()
    |> InboundNoteHelpers.fetched_at(false, Keyword.get(opts, :now, DateTime.utc_now()))
  end
end
