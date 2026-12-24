defmodule Revix.Federation do
  @moduledoc """
  Owns ActivityPub HTTP: fetching actors and objects safely, resolving inboxes,
  and delivering signed activities. Storing remote actors is
  `Federation.Actors`.
  """

  require Logger

  alias Revix.Federation.SafeHttp

  @accept ~s(application/activity+json, application/ld+json; profile="https://www.w3.org/ns/activitystreams")
  @max_body_bytes 1_048_576
  @receive_timeout 10_000

  def fetch_actor(uri), do: get_activity_json(uri)

  @doc """
  Whether a URL may be fetched: `:ok`, `{:error, :not_found}` for one on this
  site, which is never fetched over HTTP, or `{:error, :blocked}` for one on a
  blocked actor or domain.
  """
  def fetchable(url) when is_binary(url), do: url |> local_url?() |> fetchable(url)

  defp fetchable(true = _local, _url), do: {:error, :not_found}
  defp fetchable(false, url), do: url |> Revix.Blocks.blocked?() |> unblocked()

  defp unblocked(true), do: {:error, :blocked}
  defp unblocked(false), do: :ok

  @doc "Whether `url` is on this site."
  def local_url?(url),
    do: String.downcase(URI.parse(url).host || "") == Revix.URLs.local_host()

  @doc """
  Fetches any ActivityPub object by URL. A permalink may redirect or answer
  with an object whose `id` is a different URL; the object is then fetched
  again from its own `id`, which must return itself. That way a server can
  only vouch for objects it hosts.
  """
  def fetch_object(uri) do
    with {:ok, object} <- get_activity_json(uri) do
      authoritative(object, uri)
    end
  end

  defp authoritative(%{"id" => uri} = object, uri) when is_binary(uri), do: {:ok, object}

  defp authoritative(%{"id" => id}, _uri) when is_binary(id),
    do: id |> get_activity_json() |> self_identified(id)

  defp authoritative(_object, _uri), do: {:error, :invalid_object}

  defp self_identified({:ok, %{"id" => id} = object}, id), do: {:ok, object}
  defp self_identified({:ok, _other}, _id), do: {:error, :id_mismatch}
  defp self_identified(error, _id), do: error

  defp get_activity_json(uri) do
    opts =
      req_opts(
        headers: [{"accept", @accept}],
        decode_body: false,
        receive_timeout: @receive_timeout,
        into: &capped_body/2
      )

    uri
    |> SafeHttp.get(opts)
    |> decode_activity_json()
  end

  # Collects the body, giving up once it grows past the cap so a hostile
  # server can't make us hold an endless response in memory.
  defp capped_body({:data, chunk}, {request, response}) do
    body = response.body <> chunk
    collect(byte_size(body) > @max_body_bytes, body, request, response)
  end

  defp collect(true = _too_large, _body, request, response),
    do:
      {:halt,
       {request, %{response | body: "", private: Map.put(response.private, :too_large, true)}}}

  defp collect(false, body, request, response), do: {:cont, {request, %{response | body: body}}}

  defp decode_activity_json({:ok, %{private: %{too_large: true}}}), do: {:error, :too_large}

  defp decode_activity_json({:ok, %{status: 200, body: body}}) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> {:error, :invalid_json}
    end
  end

  defp decode_activity_json({:ok, %{status: status}}), do: {:error, {:http_error, status}}
  defp decode_activity_json({:error, reason}), do: {:error, reason}

  def resolve_inbox(actor_uri) do
    with {:ok, actor} <- fetch_actor(actor_uri) do
      case actor["inbox"] do
        inbox when is_binary(inbox) -> {:ok, inbox}
        _ -> {:error, :no_inbox}
      end
    end
  end

  def deliver(activity_json, inbox_url, actor) do
    body = Jason.encode!(activity_json)
    uri = URI.parse(inbox_url)
    date = format_date()
    digest = "SHA-256=" <> (:crypto.hash(:sha256, body) |> Base.encode64())
    host = host_header(uri)

    headers_to_sign = %{
      "(request-target)" => "post #{uri.path}#{query_suffix(uri.query)}",
      "host" => host,
      "date" => date,
      "digest" => digest,
      "content-type" => "application/activity+json"
    }

    key_id = "#{actor.uri}#key"

    with {:ok, private_key} <- decode_private_key(actor.private_key) do
      signature = HTTPSignatures.sign(private_key, key_id, headers_to_sign)

      req_headers = [
        {"host", host},
        {"date", date},
        {"digest", digest},
        {"content-type", "application/activity+json"},
        {"signature", signature}
      ]

      opts = req_opts(headers: req_headers, body: body)

      case SafeHttp.post(inbox_url, opts) do
        {:ok, %{status: status}} when status in 200..299 ->
          :ok

        {:ok, %{status: status}} ->
          {:error, {:http_error, status}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp host_header(%URI{scheme: scheme, host: host, port: port}) do
    if port == URI.default_port(scheme), do: host, else: "#{host}:#{port}"
  end

  defp query_suffix(nil), do: ""
  defp query_suffix(query), do: "?" <> query

  defp decode_private_key(pem) when is_binary(pem) do
    case X509.PrivateKey.from_pem(pem) do
      {:ok, key} -> {:ok, key}
      _ -> {:error, :invalid_private_key}
    end
  end

  defp format_date do
    Calendar.strftime(DateTime.utc_now(), "%a, %d %b %Y %H:%M:%S GMT")
  end

  defp req_opts(extra_opts) do
    [decode_body: true, retry: false, stub: :federation_req_plug] ++ extra_opts
  end
end
