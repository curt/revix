defmodule RevixWeb.TraceEditLiveTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.PlacesFixtures
  import Revix.TracesFixtures

  alias Revix.People
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Traces.{Trace, Waypoint}

  @osm_cafe %{
    "type" => "node",
    "id" => 4242,
    "lat" => 40.0004,
    "lon" => -105.0004,
    "tags" => %{"name" => "Trailside Cafe", "amenity" => "cafe"}
  }

  defp position(html, text) do
    {index, _length} = :binary.match(html, text)
    index
  end

  defp mount_edit(conn, trace) do
    {:ok, view, html} = live(conn, ~p"/traces/#{trace.id}/edit")
    Req.Test.allow(:overpass, self(), view.pid)
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), view.pid)
    {view, html}
  end

  # A waypoint row's text, without tags and with whitespace collapsed.
  defp waypoint_text(view, waypoint) do
    view
    |> element("#waypoint-#{waypoint.id}")
    |> render()
    |> String.replace(~r/<[^>]+>/, "")
    |> String.replace(~r/\s+/, " ")
  end

  test "signed-out visitors are sent to sign in", %{conn: conn} do
    trace = trace_fixture()

    assert {:error, {:redirect, %{to: "/people/signin"}}} =
             live(conn, ~p"/traces/#{trace.id}/edit")
  end

  describe "who may edit" do
    setup :register_and_log_in_person

    test "an unknown trace sends you to the list", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/traces", flash: %{"error" => "Trace not found."}}}} =
               live(conn, ~p"/traces/#{Revix.Ecto.Base58Id.autogenerate()}/edit")
    end

    test "a contributor who did not write the trace is turned away", %{conn: conn, person: person} do
      People.set_person_role(person, :contributor)
      trace = trace_fixture()
      path = ~p"/traces/#{trace.id}"

      assert {:error, {:redirect, %{to: ^path, flash: %{"error" => error}}}} =
               live(conn, ~p"/traces/#{trace.id}/edit")

      assert error =~ "not allowed"
    end

    test "the owner cannot edit someone else's trace", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      trace = trace_fixture()

      assert {:error, {:redirect, _}} = live(conn, ~p"/traces/#{trace.id}/edit")
    end

    test "an author who is no longer a contributor is turned away", %{conn: conn, person: person} do
      trace = trace_fixture(%{author_uri: person.uri})

      assert {:error, {:redirect, _}} = live(conn, ~p"/traces/#{trace.id}/edit")
    end
  end

  describe "the author" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => [@osm_cafe]}) end)

      trace = trace_fixture(%{author_uri: person.uri, name: "Mesa Loop"})
      start = waypoint_fixture(trace, %{kind: :start, name: "Start", position: 0})
      stop = waypoint_fixture(trace, %{kind: :stop, name: "Stop", position: 1})

      %{trace: trace, start: start, stop: stop}
    end

    test "sees the trace's waypoints", %{conn: conn, trace: trace, start: start, stop: stop} do
      {view, html} = mount_edit(conn, trace)

      assert html =~ "Mesa Loop"
      assert has_element?(view, "#waypoint-#{start.id}", "Start")
      assert has_element?(view, "#waypoint-#{stop.id}", "Stop")
    end

    test "lists waypoints in time order, untimed ones last", %{conn: conn, trace: trace} do
      waypoint_fixture(trace, %{name: "Undated Spot", kind: :marked, position: 2, time_utc: nil})

      waypoint_fixture(trace, %{
        name: "Early Mark",
        kind: :marked,
        position: 3,
        time_utc: ~U[2026-05-08 14:10:00Z]
      })

      {_view, html} = mount_edit(conn, trace)

      names =
        Regex.scan(~r/<span class="font-medium">([^<]+)<\/span>/, html, capture: :all_but_first)

      # The setup's Start and Stop are both at 14:30; they keep their order.
      assert List.flatten(names) == ["Early Mark", "Start", "Stop", "Undated Spot"]
    end

    test "shows a recording gap with when it began and ended", %{
      conn: conn,
      trace: trace,
      stop: stop
    } do
      gap =
        waypoint_fixture(trace, %{
          kind: :gap,
          name: nil,
          position: 2,
          time_utc: ~U[2026-05-08 14:23:20Z],
          end_time_utc: ~U[2026-05-08 15:20:56Z]
        })

      {view, _html} = mount_edit(conn, trace)

      assert waypoint_text(view, gap) =~ "Recording gap 08:23 MDT – 09:20 MDT"
      refute waypoint_text(view, stop) =~ "–"
    end

    test "dates a recording gap's end when it falls on another day", %{conn: conn, trace: trace} do
      gap =
        waypoint_fixture(trace, %{
          kind: :gap,
          name: nil,
          position: 2,
          time_utc: ~U[2026-05-08 05:50:00Z],
          end_time_utc: ~U[2026-05-08 06:40:00Z]
        })

      {view, _html} = mount_edit(conn, trace)

      assert waypoint_text(view, gap) =~ "23:50 MDT – 2026-05-08 00:40 MDT"
    end

    test "renames the trace", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)

      html = view |> form("#trace-form", trace: %{name: "Mesa Loop at Dawn"}) |> render_submit()

      assert html =~ "Trace saved."
      assert Repo.get!(Trace, trace.id).name == "Mesa Loop at Dawn"
      assert has_element?(view, "h1", "Mesa Loop at Dawn")
    end

    test "moves the trace to another time zone", %{conn: conn, trace: trace, stop: stop} do
      {view, _html} = mount_edit(conn, trace)

      assert has_element?(
               view,
               ~s(select[name="trace[starts_tz]"] option[value="America/Denver"][selected])
             )

      view |> form("#trace-form", trace: %{starts_tz: "America/Phoenix"}) |> render_submit()

      assert %Trace{starts_tz: "America/Phoenix", ends_tz: "America/Phoenix"} =
               Repo.get!(Trace, trace.id)

      # The stop was at 14:30 UTC: 07:30 in Phoenix, which keeps MST all year.
      assert has_element?(view, "#waypoint-#{stop.id}", "07:30 MST")
    end

    # Saving here doesn't leave the page, so the server says whether there are
    # unsaved edits; the UnsavedChanges hook trusts data-dirty.
    test "tracks unsaved edits to the name and time zone", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)
      assert has_element?(view, "#trace-form[phx-hook=UnsavedChanges][data-dirty=false]")

      view |> form("#trace-form", trace: %{name: "Mesa Loop at Dawn"}) |> render_change()
      assert has_element?(view, "#trace-form[data-dirty=true]")

      view |> form("#trace-form", trace: %{name: "Mesa Loop"}) |> render_change()
      assert has_element?(view, "#trace-form[data-dirty=false]")

      view |> form("#trace-form", trace: %{starts_tz: "America/Phoenix"}) |> render_change()
      assert has_element?(view, "#trace-form[data-dirty=true]")
    end

    test "says while typing that a name is needed", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)
      html = view |> form("#trace-form", trace: %{name: ""}) |> render_change()

      assert html =~ "can&#39;t be blank"
    end

    test "has no unsaved edits once saved", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)
      view |> form("#trace-form", trace: %{name: "Mesa Loop at Dawn"}) |> render_change()
      view |> form("#trace-form", trace: %{name: "Mesa Loop at Dawn"}) |> render_submit()

      assert has_element?(view, "#trace-form[data-dirty=false]")
    end

    test "keeps unsaved edits that fail to save", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)
      view |> form("#trace-form", trace: %{name: ""}) |> render_submit()

      assert has_element?(view, "#trace-form[data-dirty=true]")
    end

    test "needs a name", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)

      html = view |> form("#trace-form", trace: %{name: ""}) |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert Repo.get!(Trace, trace.id).name == "Mesa Loop"
    end

    test "finds nearby places for a waypoint and links an existing one", %{
      conn: conn,
      trace: trace,
      stop: stop
    } do
      place = place_fixture(%{name: "Mesa Trailhead"})
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Find place") |> render_click()
      html = wait_for_text(view, "Trailside Cafe")

      assert html =~ "Mesa Trailhead"

      view |> element("#place-results button", "Mesa Trailhead") |> render_click()

      assert Repo.get!(Waypoint, stop.id).place_uri == place.uri
      assert has_element?(view, "#waypoint-#{stop.id}", "Mesa Trailhead")
      refute has_element?(view, "#place-results")
    end

    test "lists existing places before closer OpenStreetMap results", %{
      conn: conn,
      trace: trace,
      stop: stop
    } do
      # ~110 m from the waypoint; the OSM cafe is ~55 m away
      place_fixture(%{
        name: "Mesa Trailhead",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.001}, srid: 4326}
      })

      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Find place") |> render_click()
      wait_for_text(view, "Trailside Cafe")

      html = view |> element("#place-results") |> render()

      assert position(html, "Mesa Trailhead") < position(html, "Trailside Cafe")
      assert html =~ ~r/— 111 m\s/
    end

    test "creates a place from an OpenStreetMap result", %{conn: conn, trace: trace, stop: stop} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Find place") |> render_click()
      wait_for_text(view, "Trailside Cafe")
      view |> element("#place-results button", "Trailside Cafe") |> render_click()

      assert %Place{uri: uri, osm_id: 4242} = Repo.get_by!(Place, name: "Trailside Cafe")
      assert Repo.get!(Waypoint, stop.id).place_uri == uri
    end

    test "says when OpenStreetMap cannot be reached", %{conn: conn, trace: trace, stop: stop} do
      Req.Test.stub(:overpass, &Req.Test.transport_error(&1, :timeout))
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Find place") |> render_click()

      assert wait_for_text(view, "be reached") =~ "OpenStreetMap couldn&#39;t be reached"
    end

    test "closes the place search", %{conn: conn, trace: trace, stop: stop} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Find place") |> render_click()
      wait_for_text(view, "Trailside Cafe")
      view |> element("#place-results button", "Close") |> render_click()

      refute has_element?(view, "#place-results")
    end

    test "unlinks a waypoint's place", %{conn: conn, trace: trace, stop: stop} do
      place = place_fixture(%{name: "Old Bench"})
      Repo.update!(Ecto.Changeset.change(stop, place_uri: place.uri))
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Unlink") |> render_click()

      assert Repo.get!(Waypoint, stop.id).place_uri == nil
      refute has_element?(view, "#waypoint-#{stop.id}", "Old Bench")
    end

    test "ignores waypoints of another trace", %{conn: conn, trace: trace} do
      place = place_fixture()
      other = waypoint_fixture(trace_fixture(), %{name: "Elsewhere", place_uri: place.uri})
      {view, _html} = mount_edit(conn, trace)

      render_click(view, "find_place", %{"id" => other.id})
      html = render_click(view, "unlink_place", %{"id" => other.id})

      refute has_element?(view, "#place-results")
      refute html =~ "Could not"
      assert Repo.get!(Waypoint, other.id).place_uri == place.uri
    end

    test "closing the lookup drops its running search", %{conn: conn, trace: trace, stop: stop} do
      test_pid = self()

      Req.Test.stub(:overpass, fn conn ->
        send(test_pid, {:searching, self()})
        receive do: (:answer -> Req.Test.transport_error(conn, :timeout))
      end)

      {view, _html} = mount_edit(conn, trace)
      view |> element("#waypoint-#{stop.id} button", "Find place") |> render_click()
      assert_receive {:searching, stub}
      ref = Process.monitor(stub)
      render_click(view, "close_lookup", %{})

      assert_receive {:DOWN, ^ref, :process, _, _}
      refute render(view) =~ "be reached"
    end

    test "a crashed search reports OpenStreetMap unreachable" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, place_loading: true, place_results: []}
      }

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:noreply, socket} =
                 RevixWeb.TraceEditLive.handle_async(:place_search, {:exit, :boom}, socket)

        refute socket.assigns.place_loading
        assert socket.assigns.place_search_error =~ "be reached"
      end)
    end

    test "deletes the trace after confirming", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("button", "Delete trace") |> render_click()
      assert has_element?(view, "#delete-trace-modal")

      render_click(view, "confirm_delete", %{})
      assert %{"info" => "Trace deleted."} = assert_redirect(view, "/traces")

      assert Repo.get(Trace, trace.id) == nil
    end

    test "can back out of deleting", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("button", "Delete trace") |> render_click()
      render_click(view, "cancel_delete", %{})

      refute has_element?(view, "#delete-trace-modal")
      assert Repo.get(Trace, trace.id)
    end
  end

  describe "deleting a waypoint" do
    setup [:register_and_log_in_person, :cleanup_stored_traces]

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      scope = %Revix.People.Scope{person: %{person | role: :contributor}, role: :contributor}
      {:ok, trace} = Revix.Traces.create_trace(scope, gpx_upload(), %{})
      %{trace: trace, marked: Enum.find(trace.waypoints, &(&1.kind == :marked))}
    end

    test "removes it after confirming", %{conn: conn, trace: trace, marked: marked} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{marked.id} button", "Delete") |> render_click()
      assert has_element?(view, "#delete-waypoint-modal", marked.name)

      view |> element("#delete-waypoint-modal button", "Delete") |> render_click()

      refute has_element?(view, "#waypoint-#{marked.id}")
      refute has_element?(view, "#delete-waypoint-modal")
      assert render(view) =~ "Waypoint deleted."
      assert Repo.get(Waypoint, marked.id) == nil
    end

    test "can back out", %{conn: conn, trace: trace, marked: marked} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{marked.id} button", "Delete") |> render_click()
      view |> element("#delete-waypoint-modal button", "Cancel") |> render_click()

      refute has_element?(view, "#delete-waypoint-modal")
      assert has_element?(view, "#waypoint-#{marked.id}")
      assert Repo.get(Waypoint, marked.id)
    end

    test "ignores a waypoint of another trace", %{conn: conn, trace: trace} do
      other = waypoint_fixture(trace_fixture())
      {view, _html} = mount_edit(conn, trace)

      render_click(view, "request_delete_waypoint", %{"id" => other.id})

      refute has_element?(view, "#delete-waypoint-modal")
    end

    test "ignores a confirmation with no waypoint chosen", %{conn: conn, trace: trace} do
      {view, _html} = mount_edit(conn, trace)

      render_click(view, "confirm_delete_waypoint", %{})

      assert length(Repo.preload(trace, :waypoints, force: true).waypoints) ==
               length(trace.waypoints)
    end

    @tag :capture_log
    test "says so when the waypoint can't be deleted", %{conn: conn, person: person} do
      trace = trace_fixture(%{author_uri: person.uri})
      waypoint = waypoint_fixture(trace)
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{waypoint.id} button", "Delete") |> render_click()
      view |> element("#delete-waypoint-modal button", "Delete") |> render_click()

      assert render(view) =~ "Could not delete that waypoint."
      refute has_element?(view, "#delete-waypoint-modal")
      assert has_element?(view, "#waypoint-#{waypoint.id}")
    end
  end

  describe "renaming a waypoint" do
    setup [:register_and_log_in_person, :cleanup_stored_traces]

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      scope = %Revix.People.Scope{person: %{person | role: :contributor}, role: :contributor}
      {:ok, trace} = Revix.Traces.create_trace(scope, gpx_upload(), %{})
      %{trace: trace, stop: Enum.find(trace.waypoints, &(&1.kind == :stop))}
    end

    test "renames it from its row", %{conn: conn, trace: trace, stop: stop} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Rename") |> render_click()

      assert has_element?(
               view,
               "#waypoint-name-form input[name='waypoint[name]'][value='#{stop.name}']"
             )

      view |> form("#waypoint-name-form", waypoint: %{name: "Lunch"}) |> render_submit()

      refute has_element?(view, "#waypoint-name-form")
      assert has_element?(view, "#waypoint-#{stop.id}", "Lunch")
      assert Repo.get!(Waypoint, stop.id).name == "Lunch"
    end

    test "can back out", %{conn: conn, trace: trace, stop: stop} do
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Rename") |> render_click()
      view |> element("#waypoint-name-form button", "Cancel") |> render_click()

      refute has_element?(view, "#waypoint-name-form")
      assert Repo.get!(Waypoint, stop.id).name == stop.name
    end

    test "shows why a name is refused and keeps the form open", %{
      conn: conn,
      trace: trace,
      stop: stop
    } do
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{stop.id} button", "Rename") |> render_click()

      html =
        view
        |> form("#waypoint-name-form", waypoint: %{name: String.duplicate("a", 201)})
        |> render_submit()

      assert html =~ "should be at most 200 character(s)"
      assert has_element?(view, "#waypoint-name-form")
      assert Repo.get!(Waypoint, stop.id).name == stop.name
    end

    test "ignores a waypoint of another trace, even one of yours", %{
      conn: conn,
      person: person,
      trace: trace
    } do
      scope = %Revix.People.Scope{person: %{person | role: :contributor}, role: :contributor}
      {:ok, mine} = Revix.Traces.create_trace(scope, gpx_upload(), %{})
      [other | _] = mine.waypoints
      {view, _html} = mount_edit(conn, trace)

      render_click(view, "edit_waypoint_name", %{"id" => other.id})
      refute has_element?(view, "#waypoint-name-form")

      render_submit(view, "rename_waypoint", %{"waypoint" => %{"name" => "Lunch"}})
      assert Repo.get!(Waypoint, other.id).name == other.name
    end

    @tag :capture_log
    test "says so when the waypoint can't be renamed", %{conn: conn, person: person} do
      trace = trace_fixture(%{author_uri: person.uri})
      waypoint = waypoint_fixture(trace)
      {view, _html} = mount_edit(conn, trace)

      view |> element("#waypoint-#{waypoint.id} button", "Rename") |> render_click()
      view |> form("#waypoint-name-form", waypoint: %{name: "Lunch"}) |> render_submit()

      assert render(view) =~ "Could not rename that waypoint."
      refute has_element?(view, "#waypoint-name-form")
      assert Repo.get!(Waypoint, waypoint.id).name == waypoint.name
    end
  end
end
