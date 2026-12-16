defmodule RevixWeb.TraceController do
  use RevixWeb, :controller

  alias Revix.People.Scope
  alias Revix.Traces
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Locale
  alias RevixWeb.StructuredData
  alias RevixWeb.TraceComponents

  action_fallback RevixWeb.FallbackController

  def index(conn, _params), do: index_by_format(conn, get_format(conn))

  defp index_by_format(conn, "geo"), do: geo(conn, waypoint_features(Traces.list_waypoints()))

  defp index_by_format(conn, _format) do
    site_title = conn.assigns.site.title

    conn
    |> assign(:head_links, [%{rel: "canonical", href: CanonicalRoutes.traces_index_url()}])
    |> assign_social_meta(StructuredData.traces_index_og(site_title))
    |> render(
      traces: Traces.list_traces(),
      can_upload: Scope.contributor?(conn.assigns.current_scope),
      page_title: page_title(gettext("Traces"), site_title),
      meta_description: StructuredData.index_description(:traces, site_title)
    )
  end

  def show(conn, %{"id" => id}) do
    with {:ok, trace} <- Traces.get_trace(id) do
      show_by_format(conn, trace, get_format(conn))
    end
  end

  defp show_by_format(conn, trace, "geo"), do: geo(conn, place_features(trace))

  defp show_by_format(conn, trace, _format) do
    conn
    |> assign(:head_links, [%{rel: "canonical", href: CanonicalRoutes.trace_url(trace)}])
    |> assign_social_meta(StructuredData.trace_og(trace))
    |> assign(:meta_description, StructuredData.trace_description(trace))
    |> render(
      trace: trace,
      entries: Traces.list_entries_for_trace(trace, conn.assigns.current_scope),
      tags: Revix.Tags.list_tags_for_trace(trace),
      can_edit: Traces.can_edit?(conn.assigns.current_scope, trace),
      page_title: page_title(trace.name, conn.assigns.site.title)
    )
  end

  def reprocess(conn, %{"id" => id}) do
    with {:ok, trace} <- Traces.get_trace(id) do
      conn.assigns.current_scope |> Traces.reprocess_trace(trace) |> reprocessed(conn, trace)
    end
  end

  defp reprocessed({:ok, _trace}, conn, trace),
    do:
      conn
      |> put_flash(:info, gettext("Trace reprocessed."))
      |> redirect(to: ~p"/traces/#{trace.id}")

  defp reprocessed({:error, reason}, _conn, _trace) when reason in [:unauthorized, :not_found],
    do: {:error, reason}

  defp reprocessed({:error, _reason}, conn, trace) do
    conn
    |> put_flash(:error, gettext("Couldn't reprocess the GPX."))
    |> redirect(to: ~p"/traces/#{trace.id}")
  end

  # A pin for each waypoint, linking to its trace's page.
  defp waypoint_features(waypoints) do
    Enum.map(waypoints, fn waypoint ->
      Map.merge(waypoint.coordinates, %{
        properties: %{
          name: waypoint.name || TraceComponents.kind_label(waypoint.kind),
          url: Locale.localize_path(~o"/traces/#{waypoint.trace.id}"),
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
      Map.merge(place.coordinates, %{
        properties: %{name: place.name, url: localized_url(place.url), focus: true}
      })
    end)
  end
end
