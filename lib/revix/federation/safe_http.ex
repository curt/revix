defmodule Revix.Federation.SafeHttp do
  @moduledoc """
  HTTP requests to URLs that came from remote servers or users.

  Federation hands us URLs we didn't choose: an inbound signature's `keyId`,
  an actor's `inbox` and `icon`, a note's attachments. Before each request
  (and each redirect hop) the URL must be https and its host must resolve
  only to public addresses, so nobody can point the server at localhost, the
  cloud metadata service, or the internal network.

  Redirects are followed by hand, up to three hops, so each one is checked; POSTs
  never follow redirects. A host could still change its DNS answer between
  this check and the connection (DNS rebinding); pinning the resolved
  address would close that gap.
  """

  @max_redirects 3
  @redirect_statuses [301, 302, 303, 307, 308]

  @doc """
  GETs `url`, checking it and each redirect hop. `max_body: bytes` stops
  reading a larger body and returns `{:error, :too_large}`.
  """
  def get(url, opts) do
    {max_body, opts} = Keyword.pop(opts, :max_body)

    url
    |> get(opts |> with_stub() |> with_body_limit(max_body), @max_redirects)
    |> within_limit()
  end

  def post(url, opts) do
    with :ok <- check_url(url) do
      Req.post(url, opts |> with_stub() |> Keyword.put(:redirect, false))
    end
  end

  def check_url(url) when is_binary(url) do
    url
    |> URI.parse()
    |> check_uri()
  end

  def check_url(_url), do: {:error, :unsafe_url}

  defp get(_url, _opts, -1), do: {:error, :too_many_redirects}

  defp get(url, opts, hops_left) do
    with :ok <- check_url(url),
         {:ok, response} <- Req.get(url, Keyword.put(opts, :redirect, false)) do
      follow(response, url, opts, hops_left)
    end
  end

  defp follow(%Req.Response{status: status} = response, url, opts, hops_left)
       when status in @redirect_statuses do
    response
    |> Req.Response.get_header("location")
    |> follow_location(response, url, opts, hops_left)
  end

  defp follow(response, _url, _opts, _hops_left), do: {:ok, response}

  defp follow_location([location | _], _response, url, opts, hops_left),
    do: get(url |> URI.merge(location) |> URI.to_string(), opts, hops_left - 1)

  defp follow_location([], response, _url, _opts, _hops_left), do: {:ok, response}

  defp check_uri(%URI{scheme: "https", host: host}) when is_binary(host) and host != "" do
    host
    |> addresses()
    |> all_public()
  end

  defp check_uri(_uri), do: {:error, :unsafe_url}

  defp addresses(host) do
    host
    |> String.to_charlist()
    |> :inet.parse_address()
    |> literal_or_resolved(host)
  end

  defp literal_or_resolved({:ok, ip}, _host), do: {:ok, [ip]}
  defp literal_or_resolved({:error, :einval}, host), do: resolver().resolve(host)

  defp all_public({:ok, [_ | _] = ips}),
    do: ok_if_public(Enum.all?(ips, &Revix.IpAddress.public?/1))

  defp all_public(_unresolved), do: {:error, :unsafe_url}

  defp ok_if_public(true), do: :ok
  defp ok_if_public(false), do: {:error, :unsafe_url}

  defp with_body_limit(opts, nil), do: opts

  defp with_body_limit(opts, max) when is_integer(max) and max > 0,
    do: Keyword.put(opts, :into, &collect(&1, &2, max))

  defp collect({:data, data}, {request, response}, max) do
    response = Map.update!(response, :body, &(&1 <> data))
    keep_reading(byte_size(response.body) > max, request, response)
  end

  defp keep_reading(false, request, response), do: {:cont, {request, response}}

  defp keep_reading(true, request, response),
    do: {:halt, {request, Req.Response.put_private(response, :too_large, true)}}

  defp within_limit({:ok, %Req.Response{private: %{too_large: true}}}), do: {:error, :too_large}
  defp within_limit(result), do: result

  # `stub: :some_req_plug` names the app config key holding a Req.Test stub for
  # this kind of request. Tests set it; in production it is unset and no plug
  # is added.
  defp with_stub(opts) do
    {config_key, opts} = Keyword.pop(opts, :stub)

    config_key
    |> configured_plug()
    |> put_plug(opts)
  end

  defp configured_plug(nil), do: nil
  defp configured_plug(config_key), do: Application.get_env(:revix, config_key)

  defp put_plug(nil, opts), do: opts
  defp put_plug(plug, opts), do: Keyword.put(opts, :plug, plug)

  defp resolver, do: Application.get_env(:revix, :dns_resolver, __MODULE__.InetResolver)

  defmodule InetResolver do
    @moduledoc false

    def resolve(host) do
      charlist = String.to_charlist(host)

      [:inet, :inet6]
      |> Enum.flat_map(&lookup(charlist, &1))
      |> found()
    end

    defp lookup(host, family), do: host |> :inet.getaddrs(family) |> ips()

    defp ips({:ok, ips}), do: ips
    defp ips({:error, _reason}), do: []

    defp found([]), do: {:error, :nxdomain}
    defp found(ips), do: {:ok, ips}
  end
end
