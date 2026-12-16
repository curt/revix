defmodule RevixWeb.Plugs.ForwardedProto do
  @moduledoc """
  Takes the request scheme from `X-Forwarded-Proto`, but only when the peer
  may supply it (`RevixWeb.ClientIp.scheme_proxy?/2`: `TRUSTED_PROXY_IPS`, or
  any loopback or private address when that isn't set; see DEPLOYMENT.md).
  From any other peer the header is ignored. The endpoint runs it ahead of
  `Plug.SSL`.

  The host and port are never taken from forwarded headers. URLs are built
  from the endpoint's configured URL instead, so a client can't put its own
  host into them.

  Option `:trusted_proxies` overrides the configured list, for tests; `nil`
  stands for an unset one.
  """
  @behaviour Plug

  alias RevixWeb.ClientIp

  @impl true
  def init(opts) do
    %{
      rewrite_on: Plug.RewriteOn.init([:x_forwarded_proto]),
      trusted_proxies: Keyword.get(opts, :trusted_proxies, :configured)
    }
  end

  @impl true
  def call(%Plug.Conn{remote_ip: peer} = conn, %{rewrite_on: rewrite_on} = opts) do
    peer
    |> trusted?(opts.trusted_proxies)
    |> rewrite(conn, rewrite_on)
  end

  defp trusted?(peer, :configured), do: ClientIp.scheme_proxy?(peer)
  defp trusted?(peer, trusted_proxies), do: ClientIp.scheme_proxy?(peer, trusted_proxies)

  defp rewrite(false, conn, _rewrite_on), do: conn
  defp rewrite(true, conn, rewrite_on), do: Plug.RewriteOn.call(conn, rewrite_on)
end
