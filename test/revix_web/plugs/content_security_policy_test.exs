defmodule RevixWeb.Plugs.ContentSecurityPolicyTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias RevixWeb.Plugs.ContentSecurityPolicy

  defp run(socket_origin \\ "wss://revix.example") do
    opts = ContentSecurityPolicy.init(socket_origin: fn -> socket_origin end)
    conn(:get, "/") |> ContentSecurityPolicy.call(opts)
  end

  defp directives(conn) do
    [policy] = get_resp_header(conn, "content-security-policy")

    policy
    |> String.split(";", trim: true)
    |> Map.new(fn directive ->
      [name | sources] = directive |> String.trim() |> String.split(" ")
      {name, sources}
    end)
  end

  test "assigns a nonce and allows only that nonce for inline scripts" do
    conn = run()
    nonce = conn.assigns.csp_nonce

    assert byte_size(nonce) >= 22
    assert directives(conn)["script-src"] == ["'self'", "'nonce-#{nonce}'"]
  end

  test "uses a fresh nonce on every request" do
    refute run().assigns.csp_nonce == run().assigns.csp_nonce
  end

  test "allows the LiveView socket origin for connections" do
    assert directives(run("ws://revix.example:4321"))["connect-src"] == [
             "'self'",
             "ws://revix.example:4321"
           ]
  end

  test "locks down everything else" do
    d = directives(run())

    assert d["default-src"] == ["'self'"]
    assert d["style-src"] == ["'self'"]
    assert d["img-src"] == ["'self'", "data:", "blob:", "https:"]
    assert d["object-src"] == ["'none'"]
    assert d["base-uri"] == ["'self'"]
    assert d["form-action"] == ["'self'"]
    assert d["frame-ancestors"] == ["'self'"]
  end

  test "allow_form_action/2 lets forms reach one more source, leaving the rest" do
    conn = run()
    allowed = conn |> ContentSecurityPolicy.allow_form_action("revix:") |> directives()

    assert allowed["form-action"] == ["'self'", "revix:"]
    assert Map.delete(allowed, "form-action") == Map.delete(directives(conn), "form-action")
  end

  test "socket_origin/1 maps https to wss and http to ws" do
    assert ContentSecurityPolicy.socket_origin(URI.parse("https://revix.example")) ==
             "wss://revix.example:443"

    assert ContentSecurityPolicy.socket_origin(URI.parse("http://localhost:4000")) ==
             "ws://localhost:4000"
  end

  test "media_origin/1 turns the media asset host into a CSP source" do
    assert ContentSecurityPolicy.media_origin(nil) == nil
    assert ContentSecurityPolicy.media_origin("") == nil

    assert ContentSecurityPolicy.media_origin("https://bucket.s3.us-east-1.amazonaws.com") ==
             "https://bucket.s3.us-east-1.amazonaws.com"

    assert ContentSecurityPolicy.media_origin("https://cdn.example.test:8443/media") ==
             "https://cdn.example.test:8443"

    assert ContentSecurityPolicy.media_origin("//cdn.example.test") == "cdn.example.test"
    assert ContentSecurityPolicy.media_origin("//cdn.example.test/media") == "cdn.example.test"

    assert ContentSecurityPolicy.media_origin("http://media.example.test") ==
             "http://media.example.test"
  end

  # In prod, Plug.Builder runs init/1 at compile time and escapes the result
  # into the router, so the default options must be escapable.
  test "default options can be embedded in a compiled pipeline" do
    opts = ContentSecurityPolicy.init([])

    assert Macro.escape(opts) |> Code.eval_quoted() |> elem(0) == opts
  end

  test "derives the socket origin from the endpoint url by default" do
    opts = ContentSecurityPolicy.init([])
    conn = conn(:get, "/") |> ContentSecurityPolicy.call(opts)
    %URI{scheme: scheme, host: host, port: port} = RevixWeb.Endpoint.struct_url()
    ws = if scheme == "https", do: "wss", else: "ws"

    assert List.last(directives(conn)["connect-src"]) == "#{ws}://#{host}:#{port}"
  end
end

defmodule RevixWeb.Plugs.ContentSecurityPolicyMediaTest do
  # async: false — these tests mutate the global `:waffle, :asset_host` env.
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias RevixWeb.Plugs.ContentSecurityPolicy

  setup do
    previous = Application.get_env(:waffle, :asset_host)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:waffle, :asset_host)
      else
        Application.put_env(:waffle, :asset_host, previous)
      end
    end)

    :ok
  end

  defp connect_src do
    opts = ContentSecurityPolicy.init(socket_origin: fn -> "wss://revix.example" end)

    [policy] =
      conn(:get, "/")
      |> ContentSecurityPolicy.call(opts)
      |> get_resp_header("content-security-policy")

    [directive] = policy |> String.split(";") |> Enum.filter(&String.contains?(&1, "connect-src"))
    directive |> String.trim() |> String.split(" ") |> tl()
  end

  test "allows fetching media, such as trace GPX files, from the asset host" do
    Application.put_env(:waffle, :asset_host, "https://bucket.s3.us-east-1.amazonaws.com")

    assert connect_src() == [
             "'self'",
             "wss://revix.example",
             "https://bucket.s3.us-east-1.amazonaws.com"
           ]
  end

  test "adds nothing when media is served locally" do
    Application.delete_env(:waffle, :asset_host)

    assert connect_src() == ["'self'", "wss://revix.example"]
  end
end
