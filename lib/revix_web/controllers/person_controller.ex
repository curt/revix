defmodule RevixWeb.PersonController do
  use RevixWeb, :controller

  alias Phoenix.LiveView.Controller
  alias Revix.ActivityFeed
  alias Revix.People
  alias Revix.Places
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.Locale, as: LiveLocale
  alias RevixWeb.StructuredData

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, person} <- People.get_local_person(id) do
      show_by_format(conn, person, nil, get_format(conn))
    end
  end

  def show(conn, %{"username" => username}) do
    with {:ok, person} <- People.get_local_person_by_username(username) do
      show_by_format(conn, person, username, get_format(conn))
    end
  end

  defp show_by_format(conn, person, username, "activity") when not is_nil(username),
    do: redirect(conn, to: ~p"/people/#{person.id}")

  defp show_by_format(conn, person, _username, "activity"),
    do: activity(conn, to_person_activity(person))

  defp show_by_format(conn, person, _username, "geo") do
    places = Places.get_places_for_person(person, conn.assigns.current_scope)
    geo(conn, geo_features(places))
  end

  defp show_by_format(conn, %{username: username}, nil, _format) when not is_nil(username),
    do: redirect(conn, to: ~p"/@#{username}")

  defp show_by_format(conn, person, _username, _format) do
    conn = assign(conn, :head_links, person_head_links(person))

    if conn.assigns.current_scope do
      Controller.live_render(conn, RevixWeb.PersonFeedLive,
        session: Map.put(LiveLocale.session(conn), "person_id", person.id)
      )
    else
      limit = Application.get_env(:revix, :home)[:activity_limit] || 50
      activities = ActivityFeed.build_person_activities(person, nil, limit)

      name = person.display_name || person.username
      page_title = page_title(name, conn.assigns.site.title)

      meta_description =
        gettext("%{name}'s activity on %{site}.", name: name, site: conn.assigns.site.title)

      og = StructuredData.person_og(person)

      conn
      |> assign(:json_ld, StructuredData.person_json_ld(person))
      |> assign_social_meta(og)
      |> render(:show,
        person: person,
        activities: activities,
        page_title: page_title,
        meta_description: meta_description
      )
    end
  end

  defp person_head_links(person) do
    [
      %{rel: "canonical", href: CanonicalRoutes.person_url(person)},
      %{
        rel: "alternate",
        type: "application/atom+xml",
        href: CanonicalRoutes.person_feed_atom_url(person.id)
      },
      %{
        rel: "alternate",
        type: "application/rss+xml",
        href: CanonicalRoutes.person_feed_rss_url(person.id)
      }
    ]
  end

  defp geo_features(places) do
    Enum.map(places, fn p ->
      Map.merge(p.coordinates, %{properties: %{name: p.name, url: localized_url(p.url)}})
    end)
  end
end
