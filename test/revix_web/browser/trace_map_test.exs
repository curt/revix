defmodule RevixWeb.Browser.TraceMapTest do
  use RevixWeb.BrowserCase,
    async: true,
    parameterize: [%{browser_pool: :chromium}, %{browser_pool: :webkit}]

  import Revix.TracesFixtures

  alias Revix.Traces

  test "draws the trace's GPX on its map", %{conn: conn} do
    {:ok, trace} = Traces.create_trace(scope_fixture(:contributor), gpx_upload(), %{})
    on_exit(fn -> remove_trace_files(trace) end)

    conn
    |> visit(~p"/traces/#{trace.id}")
    |> assert_has("#map .leaflet-overlay-pane path")
    # Real tiles are 256px wide; see BrowserCase.stub_external_requests/1.
    |> assert_has("#map .leaflet-tile-loaded")
    |> evaluate("document.querySelector('.leaflet-tile-loaded').naturalWidth", &assert(&1 == 1))
  end
end
