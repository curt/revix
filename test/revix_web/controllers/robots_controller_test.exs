defmodule RevixWeb.RobotsControllerTest do
  use RevixWeb.ConnCase, async: true

  alias RevixWeb.RobotsController

  describe "GET /robots.txt" do
    test "returns 200 with text/plain content type", %{conn: conn} do
      conn = get(conn, "/robots.txt")
      assert conn.status == 200
      [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "text/plain"
    end

    test "allows all crawlers", %{conn: conn} do
      conn = get(conn, "/robots.txt")
      body = response(conn, 200)
      assert body =~ "User-agent: *"
      assert body =~ ~r{^Allow: /$}m
    end

    test "disallows sign-in in every configured locale", %{conn: conn} do
      body = conn |> get("/robots.txt") |> response(200)

      for locale <- RevixWeb.Locale.locales() do
        path = RevixWeb.Locale.localize_path("/people/signin", locale)
        assert body =~ ~r{^Disallow: #{path}$}m
      end
    end

    test "includes an absolute Sitemap directive", %{conn: conn} do
      conn = get(conn, "/robots.txt")
      body = response(conn, 200)
      assert body =~ "Sitemap: #{RevixWeb.Endpoint.url()}/sitemap.xml"
    end

    test "is accessible without authentication", %{conn: conn} do
      conn = get(conn, "/robots.txt")
      assert conn.status == 200
    end
  end

  describe "body/2" do
    test "disallows sign-in once per locale given, default unprefixed" do
      disallows =
        "https://example.test/sitemap.xml"
        |> RobotsController.body(["en", "de", "fr"])
        |> String.split("\n")
        |> Enum.filter(&String.starts_with?(&1, "Disallow:"))

      assert disallows == [
               "Disallow: /people/signin",
               "Disallow: /de/people/signin",
               "Disallow: /fr/people/signin"
             ]
    end

    test "ends with the given sitemap URL" do
      assert RobotsController.body("https://example.test/s.xml", ["en"]) =~
               ~r{\n\nSitemap: https://example.test/s.xml\n$}
    end
  end
end
