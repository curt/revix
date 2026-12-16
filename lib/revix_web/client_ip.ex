defmodule RevixWeb.ClientIp do
  @moduledoc """
  The client's IP address, for per-client limits.

  Only explicitly configured proxy peers can supply a forwarded address.
  The edge proxy must append the address of its immediate client or replace
  the header entirely (see DEPLOYMENT.md).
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

  defp trusted_proxies, do: Application.get_env(:revix, :trusted_proxy_ips, @loopback)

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
