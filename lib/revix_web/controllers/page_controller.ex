defmodule RevixWeb.PageController do
  use RevixWeb, :controller

  alias Phoenix.LiveView.Controller
  alias Revix.ActivityFeed
  alias Revix.Places
  alias Revix.Sites
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.Locale, as: LiveLocale
  alias RevixWeb.StructuredData

  plug RevixWeb.Plugs.EntryLocale when action == :index

  def index(conn, _params) do
    case get_format(conn) do
      "geo" ->
        places = Places.get_local_places()
        geo(conn, geo_features(places))

      _ ->
        render_home(conn)
    end
  end

  defp render_home(conn) do
    if conn.assigns.current_scope do
      Controller.live_render(conn, RevixWeb.HomeFeedLive, session: LiveLocale.session(conn))
    else
      limit = Application.get_env(:revix, :home)[:activity_limit] || 50
      activities = ActivityFeed.build_feed_activities(nil, limit)
      site = conn.assigns.site
      og = StructuredData.home_og(site.title, site.description)

      conn
      |> assign(:head_links, [%{rel: "canonical", href: CanonicalRoutes.home_url()}])
      |> assign_social_meta(og)
      |> assign(:json_ld, StructuredData.home_json_ld(site.title, site.description))
      |> render(:home,
        activities: activities,
        description_html: Sites.description_html(site),
        page_title: Sites.page_title(site),
        meta_description: site.description
      )
    end
  end

  defp geo_features(places) do
    Enum.map(places, fn p ->
      Map.merge(p.coordinates, %{properties: %{name: p.name, url: localized_url(p.url)}})
    end)
  end
end
