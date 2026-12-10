defmodule RevixWeb.Plugs.LocalePrefixTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias RevixWeb.Plugs.LocalePrefix

  defp run(conn), do: LocalePrefix.call(conn, LocalePrefix.init([]))

  describe "the default locale's prefix" do
    test "redirects permanently to the unprefixed path, keeping the query" do
      conn = conn(:get, "/en/posts/abc?x=1") |> run()

      assert conn.halted
      assert conn.status == 301
      assert get_resp_header(conn, "location") == ["/posts/abc?x=1"]
    end

    test "redirects the bare prefix to the home page" do
      conn = conn(:get, "/en") |> run()

      assert conn.status == 301
      assert get_resp_header(conn, "location") == ["/"]
    end

    test "redirects HEAD requests too" do
      assert %{status: 301} = conn(:head, "/en/posts") |> run()
    end

    test "leaves other methods alone" do
      conn = conn(:post, "/en/posts") |> run()
      refute conn.halted
    end
  end

  describe "another locale's prefix" do
    test "sends ActivityPub requests to the unprefixed URL" do
      for accept <- ["application/activity+json", ~s(application/ld+json; profile="x")] do
        conn = conn(:get, "/fr/posts/abc?x=1") |> put_req_header("accept", accept) |> run()

        assert conn.halted
        assert conn.status == 302
        assert get_resp_header(conn, "location") == ["/posts/abc?x=1"]
        assert get_resp_header(conn, "vary") == ["accept"]
      end
    end

    test "marks localized pages as varying by Accept, since ActivityPub clients get a redirect" do
      for method <- [:get, :head] do
        conn = conn(method, "/fr/posts/abc") |> put_req_header("accept", "text/html") |> run()
        refute conn.halted
        assert get_resp_header(conn, "vary") == ["accept"]
      end

      for path <- ["/posts/abc", "/de/posts"] do
        assert get_resp_header(conn(:get, path) |> run(), "vary") == []
      end
    end

    test "passes HTML and GeoJSON requests through" do
      for accept <- ["text/html", "application/geo+json"] do
        conn = conn(:get, "/fr/posts/abc") |> put_req_header("accept", accept) |> run()
        refute conn.halted
        assert conn.status == nil
      end
    end

    test "passes requests without an Accept header through" do
      refute (conn(:get, "/fr/posts/abc") |> run()).halted
    end
  end

  test "never redirects off the site" do
    for path <- [
          "/en//evil.example",
          "/en/\\evil.example",
          "/en/\\/evil.example",
          "/en///evil.example/x?y=1"
        ] do
      location = conn(:get, path) |> run() |> get_resp_header("location") |> hd()
      assert String.starts_with?(location, "/")
      refute String.match?(location, ~r{^/[/\\]}), "#{path} redirected to #{location}"
    end

    conn =
      conn(:get, "/fr//evil.example")
      |> put_req_header("accept", "application/activity+json")
      |> run()

    assert get_resp_header(conn, "location") == ["/evil.example"]
  end

  test "passes unprefixed and unknown-prefix paths through" do
    for path <- ["/posts/abc", "/de/posts", "/entries/x/likes"] do
      conn = conn(:get, path) |> put_req_header("accept", "application/activity+json") |> run()
      refute conn.halted
    end
  end
end
