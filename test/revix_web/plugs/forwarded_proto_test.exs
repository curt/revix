defmodule RevixWeb.Plugs.ForwardedProtoTest do
  use ExUnit.Case, async: true

  import Plug.Test
  import Plug.Conn

  alias RevixWeb.Plugs.ForwardedProto

  defp call(remote_ip, headers, opts \\ []) do
    conn = %{conn(:get, "http://app.example/") | remote_ip: remote_ip}

    headers
    |> Enum.reduce(conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    |> ForwardedProto.call(ForwardedProto.init(opts))
  end

  test "takes the scheme from X-Forwarded-Proto sent by a local proxy" do
    conn = call({127, 0, 0, 1}, [{"x-forwarded-proto", "https"}])
    assert conn.scheme == :https
    assert conn.port == 443
  end

  test "takes the scheme from X-Forwarded-Proto sent by a configured proxy" do
    conn = call({10, 0, 0, 7}, [{"x-forwarded-proto", "https"}], trusted_proxies: [{10, 0, 0, 7}])
    assert conn.scheme == :https
  end

  test "ignores a private peer missing from the configured proxies" do
    conn = call({10, 0, 0, 7}, [{"x-forwarded-proto", "https"}], trusted_proxies: [{10, 0, 0, 8}])
    assert conn.scheme == :http
  end

  test "without configured proxies, trusts loopback and private peers, as a Docker gateway is" do
    for peer <- [
          {172, 16, 0, 1},
          {172, 17, 0, 1},
          {172, 31, 255, 254},
          {10, 0, 0, 7},
          {192, 168, 1, 2},
          {0, 0, 0, 0, 0, 0, 0, 1},
          {0xFD00, 0, 0, 0, 0, 0, 0, 1},
          {0, 0, 0, 0, 0, 0xFFFF, 0xAC11, 0x0001}
        ] do
      conn = call(peer, [{"x-forwarded-proto", "https"}], trusted_proxies: nil)
      assert conn.scheme == :https, inspect(peer)
    end
  end

  test "without configured proxies, ignores public and other special-use peers" do
    for peer <- [
          {93, 184, 216, 34},
          {172, 15, 255, 255},
          {172, 32, 0, 1},
          {100, 64, 0, 1},
          {169, 254, 0, 1},
          {0x2002, 0x0A00, 0x0007, 0, 0, 0, 0, 1},
          {0x2606, 0x4700, 0, 0, 0, 0, 0, 1}
        ] do
      conn = call(peer, [{"x-forwarded-proto", "https"}], trusted_proxies: nil)
      assert conn.scheme == :http, inspect(peer)
    end
  end

  test "reads the configured proxies when given none, trusting private peers if unset" do
    assert call({172, 17, 0, 1}, [{"x-forwarded-proto", "https"}]).scheme == :https
  end

  test "ignores X-Forwarded-Proto from a public client" do
    assert call({93, 184, 216, 34}, [{"x-forwarded-proto", "https"}]).scheme == :http
  end

  test "never takes the host or port from forwarded headers" do
    conn =
      call({127, 0, 0, 1}, [
        {"x-forwarded-host", "evil.example"},
        {"x-forwarded-port", "8443"}
      ])

    assert conn.host == "app.example"
    assert conn.port == 80
  end
end
