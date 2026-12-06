defmodule RevixWeb.TagFeedController do
  @moduledoc "A tag's Atom and RSS feeds: its published checkins and posts."
  use Phoenix.Controller, formats: [:atom, :rss]

  import Plug.Conn

  alias Revix.ActivityFeed
  alias Revix.Sites
  alias Revix.Tags
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.FeedController

  def atom(conn, %{"id" => id}), do: render_tag_feed(conn, id, :atom)

  def rss(conn, %{"id" => id}), do: render_tag_feed(conn, id, :rss)

  defp render_tag_feed(conn, id, format),
    do: id |> Tags.get_tag() |> render_for_tag(conn, format)

  defp render_for_tag({:error, :not_found}, conn, _format), do: send_resp(conn, 404, "Not Found")

  defp render_for_tag({:ok, tag}, conn, format) do
    limit = Application.get_env(:revix, :home)[:activity_limit] || 50
    activities = ActivityFeed.build_tag_activities(tag, nil, limit)
    site = Sites.get_site_or_default(CanonicalRoutes.home_url())

    FeedController.render_feed(conn, format, activities, tag_feed_meta(tag, site, format))
  end

  defp tag_feed_meta(tag, site, format) do
    feed_url = tag_feed_url(tag.id, format)

    %{
      feed_title: "#{tag.name} — #{site.title}",
      feed_subtitle: "Posts and check-ins tagged “#{tag.name}”",
      feed_id: feed_url,
      feed_self_url: feed_url,
      feed_alternate_url: CanonicalRoutes.tag_url(tag)
    }
  end

  defp tag_feed_url(id, :atom), do: CanonicalRoutes.tag_feed_atom_url(id)
  defp tag_feed_url(id, :rss), do: CanonicalRoutes.tag_feed_rss_url(id)
end
