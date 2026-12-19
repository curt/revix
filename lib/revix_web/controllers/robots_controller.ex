defmodule RevixWeb.RobotsController do
  @moduledoc """
  Serves `robots.txt`: crawl everything but sign-in, in every locale.
  """

  use RevixWeb, :controller

  alias RevixWeb.Locale

  def index(conn, _params) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(200, body(url(conn, ~p"/sitemap.xml"), Locale.locales()))
  end

  @doc "The `robots.txt` text for `sitemap_url` and `locales`."
  def body(sitemap_url, locales) do
    """
    User-agent: *
    Allow: /
    #{Enum.map_join(locales, &disallow_sign_in/1)}
    Sitemap: #{sitemap_url}
    """
  end

  defp disallow_sign_in(locale),
    do: "Disallow: #{Locale.localize_path("/people/signin", locale)}\n"
end
