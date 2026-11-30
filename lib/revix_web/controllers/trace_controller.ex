defmodule RevixWeb.TraceController do
  use RevixWeb, :controller

  alias Revix.People.Scope
  alias Revix.Traces
  alias RevixWeb.TraceComponents

  action_fallback RevixWeb.FallbackController

  def index(conn, _params), do: index_by_format(conn, get_format(conn))

  defp index_by_format(conn, "geo"), do: geo(conn, waypoint_features(Traces.list_waypoints()))

  defp index_by_format(conn, _format) do
    render(conn,
      traces: Traces.list_traces(),
      can_upload: Scope.contributor?(conn.assigns.current_scope),
      page_title: "Traces · #{conn.assigns.site.title}"
    )
  end

  def show(conn, %{"id" => id}) do
    with {:ok, trace} <- Traces.get_trace(id) do
      show_by_format(conn, trace, get_format(conn))
    end
  end

  defp show_by_format(conn, trace, "geo"), do: geo(conn, place_features(trace))

  defp show_by_format(conn, trace, _format) do
    render(conn,
      trace: trace,
      entries: Traces.list_entries_for_trace(trace),
      can_edit: Traces.can_edit?(conn.assigns.current_scope, trace),
      page_title: "#{trace.name} · #{conn.assigns.site.title}"
    )
  end

  # A pin for each waypoint, linking to its trace's page.
  defp waypoint_features(waypoints) do
    Enum.map(waypoints, fn waypoint ->
      Map.merge(waypoint.coordinates, %{
        properties: %{
          name: waypoint.name || TraceComponents.kind_label(waypoint.kind),
          url: ~p"/traces/#{waypoint.trace.id}",
          link_text: waypoint.trace.name
        }
      })
    end)
  end

  defp place_features(trace) do
    trace.waypoints
    |> Enum.filter(& &1.place)
    |> Enum.uniq_by(& &1.place_uri)
    |> Enum.map(fn %{place: place} ->
      Map.merge(place.coordinates, %{properties: %{name: place.name, url: place.url, focus: true}})
    end)
  end
end
