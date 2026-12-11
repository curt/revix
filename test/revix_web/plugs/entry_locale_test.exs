defmodule RevixWeb.Plugs.EntryLocaleTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias RevixWeb.Plugs.EntryLocale

  defp home(path \\ "/", format \\ "html") do
    conn(:get, path) |> Phoenix.Controller.put_format(format)
  end

  defp run(conn), do: EntryLocale.call(conn, EntryLocale.init([]))

  defp redirected_to(conn) do
    assert conn.halted
    assert conn.status == 302
    hd(get_resp_header(conn, "location"))
  end

  defp assert_uncached(conn) do
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "vary") == ["cookie, accept-language"]
  end

  test "sends a reader whose saved language isn't the default to its home page" do
    conn = home() |> put_req_cookie("locale", "fr") |> run()

    assert redirected_to(conn) == "/fr"
    assert_uncached(conn)
  end

  test "a saved default language wins over the browser's languages" do
    conn =
      home()
      |> put_req_cookie("locale", "en")
      |> put_req_header("accept-language", "fr")
      |> run()

    refute conn.halted
    assert_uncached(conn)
  end

  test "without a saved language, follows the browser's preferred supported language" do
    conn = home() |> put_req_header("accept-language", "de, fr;q=0.8, en;q=0.5") |> run()
    assert redirected_to(conn) == "/fr"
  end

  test "ignores a saved language that isn't supported" do
    conn =
      home()
      |> put_req_cookie("locale", "de")
      |> put_req_header("accept-language", "fr")
      |> run()

    assert redirected_to(conn) == "/fr"
  end

  test "stays on the default home page when nothing prefers another language" do
    for header <- ["en-US,fr;q=0.5", "de"] do
      conn = home() |> put_req_header("accept-language", header) |> run()
      refute conn.halted
      assert_uncached(conn)
    end

    refute (home() |> run()).halted
  end

  test "keeps the query when sending a reader to another language's home page" do
    conn =
      home("/?utm_source=news&page=2") |> put_req_header("accept-language", "fr") |> run()

    assert redirected_to(conn) == "/fr?utm_source=news&page=2"
  end

  test "saves a language picked with ?locale= and drops it from the address" do
    for {path, location} <- [
          {"/?locale=en", "/"},
          {"/?locale=fr&utm_source=news", "/fr?utm_source=news"}
        ] do
      conn = home(path) |> put_req_header("accept-language", "fr") |> run()

      locale =
        path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("locale")

      assert redirected_to(conn) == location

      assert %{value: ^locale, max_age: 31_536_000, same_site: "Lax", path: "/", http_only: false} =
               conn.resp_cookies["locale"]

      assert_uncached(conn)
    end
  end

  test "ignores a ?locale= that isn't supported" do
    conn = home("/?locale=de") |> put_req_header("accept-language", "fr") |> run()

    assert redirected_to(conn) == "/fr?locale=de"
    refute Map.has_key?(conn.resp_cookies, "locale")
  end

  test "leaves localized home pages and other formats alone" do
    for conn <- [home("/fr"), home("/", "geo")] do
      conn = conn |> put_req_cookie("locale", "fr") |> run()
      refute conn.halted
      assert get_resp_header(conn, "vary") == []
    end
  end
end
