defmodule RevixWeb.ClientIp do
  @moduledoc """
  Which peers are trusted proxies, and the client IP address they forward,
  for per-client limits.

  Only explicitly configured proxy peers can supply a forwarded address.
  The edge proxy must append the address of its immediate client or replace
  the header entirely (see DEPLOYMENT.md). The forwarded scheme is trusted
  more widely: see `scheme_proxy?/2`.
  """

  import Bitwise

  @loopback [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]

  def get(conn, trusted_proxies \\ trusted_proxies())

  def get(%Plug.Conn{remote_ip: peer} = conn, trusted_proxies) do
    if trusted_proxy?(peer, trusted_proxies),
      do: forwarded_ip(conn),
      else: normalize(peer)
  end

  @doc """
  Whether `peer` is one of the proxies allowed to supply forwarded headers:
  `TRUSTED_PROXY_IPS`, or loopback when that isn't set.
  """
  def trusted_proxy?(peer, trusted_proxies \\ trusted_proxies()),
    do: Enum.any?(trusted_proxies, &(normalize(&1) == normalize(peer)))

  defp trusted_proxies, do: configured_proxies() || @loopback

  @doc """
  Whether `peer` may supply the request scheme: one of `TRUSTED_PROXY_IPS`, or
  any loopback or private address when that isn't set. A forged scheme only
  affects the forger's own request, and a proxy on a container network has
  no fixed address to list.
  """
  def scheme_proxy?(peer, trusted_proxies \\ configured_proxies())

  def scheme_proxy?(peer, nil), do: peer |> normalize() |> private?()
  def scheme_proxy?(peer, trusted_proxies), do: trusted_proxy?(peer, trusted_proxies)

  defp configured_proxies, do: Application.get_env(:revix, :trusted_proxy_ips)

  # Loopback, RFC 1918 and IPv6 unique-local addresses.
  defp private?({127, _, _, _}), do: true
  defp private?({10, _, _, _}), do: true
  defp private?({172, b, _, _}) when b in 16..31, do: true
  defp private?({192, 168, _, _}), do: true
  defp private?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp private?({a, _, _, _, _, _, _, _}) when a in 0xFC00..0xFDFF, do: true
  defp private?(_ip), do: false

  defp forwarded_ip(conn) do
    conn
    |> Plug.Conn.get_req_header("x-forwarded-for")
    |> List.last("")
    |> String.split(",")
    |> List.last()
    |> String.trim()
    |> String.to_charlist()
    |> :inet.parse_address()
    |> parsed_or(conn.remote_ip)
    |> normalize()
  end

  defp normalize({0, 0, 0, 0, 0, 0xFFFF, hi, lo}),
    do: {hi >>> 8, hi &&& 0xFF, lo >>> 8, lo &&& 0xFF}

  defp normalize(ip), do: ip

  defp parsed_or({:ok, ip}, _peer), do: ip
  defp parsed_or({:error, _reason}, peer), do: peer
end
