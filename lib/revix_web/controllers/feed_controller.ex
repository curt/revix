defmodule RevixWeb.FeedController do
  use Phoenix.Controller, formats: [:html, :json, :atom, :rss]

  use Gettext, backend: RevixWeb.Gettext
  import Plug.Conn

  alias Revix.ActivityFeed
  alias Revix.Sites
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.FeedResponse

  def index(conn, _params), do: render_site_feed(conn, :atom)

  def rss(conn, _params), do: render_site_feed(conn, :rss)

  defp render_site_feed(conn, format) do
    limit = ActivityFeed.activity_limit()
    activities = ActivityFeed.build_feed_activities(nil, limit)
    site = Sites.get_site_or_default(CanonicalRoutes.home_url())

    FeedResponse.render(conn, format, activities, site_feed_meta(site, format))
  end

  defp site_feed_meta(site, format) do
    feed_url = RevixWeb.Endpoint.url() <> feed_path(format)

    FeedResponse.meta(
      "#{site.title} — activity",
      "Posts, check-ins, and likes",
      feed_url,
      RevixWeb.Endpoint.url()
    )
  end

  defp feed_path(:atom), do: "/feed.atom"
  defp feed_path(:rss), do: "/feed.rss"
end
