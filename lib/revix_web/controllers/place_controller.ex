defmodule RevixWeb.PlaceController do
  use RevixWeb, :controller

  alias Revix.Entries
  alias Revix.Likes
  alias Revix.Places
  alias Revix.Traces
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.StructuredData

  action_fallback RevixWeb.FallbackController

  # Trace lines drawn on a place's map; the page still lists them all.
  @map_trace_limit 5

  def index(conn, _) do
    places = Places.get_local_places()
    index_by_format(conn, places, get_format(conn))
  end

  defp index_by_format(conn, places, "geo"), do: geo(conn, index_geo_features(places))

  defp index_by_format(conn, places, _) do
    site_title = conn.assigns.site.title
    og = StructuredData.places_index_og(site_title)

    conn
    |> assign(:head_links, [%{rel: "canonical", href: CanonicalRoutes.places_index_url()}])
    |> assign_social_meta(og)
    |> render(
      places: places,
      page_title: page_title(gettext("Places"), site_title),
      meta_description: StructuredData.index_description(:places, site_title)
    )
  end

  defp index_geo_features(places) do
    Enum.map(places, fn p ->
      Map.merge(p.coordinates, %{properties: %{name: p.name, url: localized_url(p.url)}})
    end)
  end

  def show(conn, %{"id" => id} = params) do
    with {:ok, place} <- Places.get_local_place(id) do
      nearby = Places.get_local_places_near(place)
      checkins = Entries.get_local_checkins_for_place(place, scope: conn.assigns[:current_scope])
      posts = Entries.get_local_posts_for_place(place, scope: conn.assigns[:current_scope])
      show_by_format(conn, place, checkins, posts, nearby, params["slug"], get_format(conn))
    end
  end

  defp show_by_format(conn, place, _checkins, _posts, _nearby, _, "activity"),
    do: activity(conn, to_place_activity(place))

  defp show_by_format(conn, place, _checkins, _posts, nearby, _, "geo"),
    do: geo(conn, show_geo_features(place, nearby))

  defp show_by_format(conn, place, checkins, posts, nearby, _, _) do
    canonical = place_path(place)

    if canonical != conn.request_path do
      conn |> put_status(301) |> redirect(to: canonical)
    else
      uris = Enum.map(checkins, & &1.uri)
      like_counts = Likes.count_active_likes_by_object_uris(uris)
      og = StructuredData.place_og(place)

      conn
      |> assign(:json_ld, StructuredData.place_json_ld(place))
      |> assign(:head_links, [
        %{rel: "canonical", href: CanonicalRoutes.place_url(place)},
        %{
          rel: "alternate",
          type: "application/activity+json",
          href: CanonicalRoutes.place_uri(place)
        }
      ])
      |> assign_social_meta(og)
      |> assign(:meta_description, StructuredData.place_description(place))
      |> render(
        place: place,
        checkins: checkins,
        posts: posts,
        nearby: nearby,
        traces: Traces.list_traces_for_place(place),
        map_trace_limit: @map_trace_limit,
        like_counts: like_counts,
        page_title: page_title(place.name, conn.assigns.site.title)
      )
    end
  end

  defp show_geo_features(place, nearby) do
    [
      Map.merge(place.coordinates, %{
        properties: %{name: place.name, url: localized_url(place.url), focus: true}
      })
      | Enum.map(nearby, fn n ->
          Map.merge(n.place.coordinates, %{
            properties: %{name: n.place.name, url: localized_url(n.place.url)}
          })
        end)
    ]
  end
end
