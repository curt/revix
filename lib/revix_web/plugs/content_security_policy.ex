defmodule RevixWeb.Plugs.ContentSecurityPolicy do
  @moduledoc """
  Sets a Content-Security-Policy header and assigns `:csp_nonce` for the
  root layout's inline script.

  Scripts are limited to same-origin files and the per-request nonce, so
  injected markup can't run inline handlers or `javascript:` URLs. Images may
  come from any https host because Markdown and federated posts embed remote
  images (custom emoji, for example), and images can't run script.
  Connections may also reach the media asset host, where maps fetch trace
  GPX files from.
  """
  @behaviour Plug

  import Plug.Conn

  # In prod, init/1 runs at compile time and its result is escaped into the
  # router, so the default must not be an anonymous function.
  @impl Plug
  def init(opts), do: Keyword.get(opts, :socket_origin)

  @impl Plug
  def call(conn, socket_origin) do
    nonce = 18 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    conn
    |> assign(:csp_nonce, nonce)
    |> put_resp_header("content-security-policy", policy(nonce, resolve(socket_origin)))
  end

  @doc """
  Lets forms on this response also submit to `source`, such as an app's
  `revix:` redirect scheme, which a redirect after a form post must match.
  """
  def allow_form_action(conn, source) do
    update_resp_header(
      conn,
      "content-security-policy",
      "",
      &String.replace(&1, "form-action 'self'", "form-action 'self' #{source}")
    )
  end

  defp resolve(nil), do: socket_origin(RevixWeb.Endpoint.struct_url())
  defp resolve(socket_origin), do: socket_origin.()

  defp policy(nonce, socket_origin) do
    [
      "default-src 'self'",
      "script-src 'self' 'nonce-#{nonce}'",
      "style-src 'self'",
      "img-src 'self' data: blob: https:",
      Enum.join(["connect-src 'self'", socket_origin | media_sources()], " "),
      "object-src 'none'",
      "base-uri 'self'",
      "form-action 'self'",
      "frame-ancestors 'self'"
    ]
    |> Enum.join("; ")
  end

  defp media_sources,
    do: :waffle |> Application.get_env(:asset_host) |> media_origin() |> List.wrap()

  @doc """
  The CSP source for the media asset host: its origin, or its bare host when
  the asset host is protocol-relative. Nil when media is served locally.
  """
  def media_origin(nil), do: nil
  def media_origin(""), do: nil
  def media_origin("//" <> rest), do: rest |> String.split("/") |> hd()

  def media_origin(asset_host) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(asset_host)
    "#{scheme}://#{host}#{port_suffix(scheme, port)}"
  end

  defp port_suffix("https", 443), do: ""
  defp port_suffix("http", 80), do: ""
  defp port_suffix(_scheme, port), do: ":#{port}"

  @doc "The websocket origin (scheme, host, and port) for an endpoint URL."
  def socket_origin(%URI{scheme: scheme, host: host, port: port}),
    do: "#{socket_scheme(scheme)}://#{host}:#{port}"

  defp socket_scheme("https"), do: "wss"
  defp socket_scheme(_), do: "ws"
end
