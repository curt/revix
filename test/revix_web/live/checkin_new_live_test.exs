defmodule RevixWeb.CheckinNewLiveTest do
  use RevixWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Revix.PlacesFixtures
  import Revix.PeopleFixtures

  alias Revix.EntryPeople
  alias Revix.People

  # ── Authentication ──────────────────────────────────────────────────────────

  describe "unauthenticated access" do
    test "redirects to sign in when not authenticated", %{conn: conn} do
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/checkins/new")
      assert path =~ "/people/signin"
    end
  end

  # ── Mount ───────────────────────────────────────────────────────────────────

  describe "authenticated mount" do
    setup :register_and_log_in_person

    test "renders new checkin form", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/checkins/new")
      assert html =~ "New Check-in"
      assert html =~ "locate-btn"
      assert html =~ "Time Zone"
    end

    test "announces location status to screen readers and offers a Places fallback", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      assert has_element?(view, "#locate-status[aria-live=polite]")
      assert has_element?(view, "#locate-fallback[hidden] a[href='/places']")
    end

    test "includes timezone select", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/checkins/new")
      assert html =~ "America/New_York"
      assert html =~ "Europe/London"
    end

    test "includes visibility toggle with all four options", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/checkins/new")
      assert html =~ ~s(name="checkin[visibility]")
      assert html =~ ~s(data-visibility="public")
      assert html =~ ~s(data-visibility-option="public")
      assert html =~ ~s(data-visibility-option="instance")
      assert html =~ ~s(data-visibility-option="followers")
      assert html =~ ~s(data-visibility-option="private")

      # The hidden input must live inside the phx-hook element, otherwise the
      # hook cannot sync its value when an option is clicked.
      assert html =~
               ~r/<div[^>]*phx-hook="VisibilityToggle".*?<input type="hidden"[^>]*name="checkin\[visibility\]"[^>]*\/>/s
    end

    test "does not show manual place entry for non-owner", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/checkins/new")
      # Owner-only manual place entry should not appear before geolocation runs
      refute html =~ "Enter manually..."
    end

    test "shows place section and companion section", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/checkins/new")
      assert html =~ "Companions"
      assert html =~ "Photos"
    end
  end

  # ── Owner vs Non-owner ──────────────────────────────────────────────────────

  describe "owner capabilities" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :owner)
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    test "owner sees manual place entry option after locate", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      html = render(view)

      assert html =~ place.name
      assert html =~ "Enter manually..."
    end

    test "publish validates manual place fields before opening the dialog", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      params = %{
        "action" => "publish",
        "checkin" => checkin_params(),
        "place_manual" => %{"name" => "", "latitude" => "", "longitude" => ""}
      }

      render_submit(view, "submit", params)
      refute has_element?(view, "dialog")
      assert has_element?(view, "#place_manual_name[aria-invalid=true]")
      assert has_element?(view, "#place_manual_latitude[aria-invalid=true]")
      assert has_element?(view, "#place_manual_longitude[aria-invalid=true]")
      assert_push_event(view, "focus-element", %{id: "place_manual_name"})
      assert Revix.Repo.aggregate(Revix.Places.Place, :count) == 0

      corrected = %{"name" => "Review Cafe", "latitude" => "40.0", "longitude" => "-105.0"}
      render_submit(view, "submit", %{params | "place_manual" => corrected})
      assert has_element?(view, "#publish-checkin-modal")
      assert Revix.Repo.aggregate(Revix.Places.Place, :count) == 0
      assert {:error, {:redirect, _}} = render_click(view, "confirm_publish", %{})
    end

    test "publish validates check-in details before creating a manual place", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      render_submit(view, "submit", %{
        "action" => "publish",
        "checkin" => %{"starts_at_local" => "", "starts_tz" => "Etc/UTC"},
        "place_manual" => %{
          "name" => "Review Cafe",
          "latitude" => "40.0",
          "longitude" => "-105.0"
        }
      })

      refute has_element?(view, "dialog")
      assert has_element?(view, "#checkin_starts_at_local[aria-invalid=true]")
      assert_push_event(view, "focus-element", %{id: "checkin_starts_at_local"})
      assert Revix.Repo.aggregate(Revix.Places.Place, :count) == 0
    end
  end

  # ── Place Search (locate event) ──────────────────────────────────────────────

  describe "locate event" do
    setup :register_and_log_in_person

    setup do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    test "renders place results after locate with nearby places", %{conn: conn} do
      place =
        place_fixture(%{
          name: "Test Cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      html = render(view)

      assert html =~ place.name
    end

    test "marks the selected place with aria-pressed, not only color", %{conn: conn} do
      place =
        place_fixture(%{
          name: "Pressed Cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      wait_for_place_search(view)

      assert has_element?(view, "h3", "Nearby Places")
      assert has_element?(view, "button[phx-click=select_place][aria-pressed=false]", place.name)

      view |> element("button[phx-click=select_place]", place.name) |> render_click()
      # Selecting closes the list; reopen it to see the selection.
      render_click(view, "toggle_place_list", %{})

      assert has_element?(view, "button[phx-click=select_place][aria-pressed=true]", place.name)
    end

    test "renders no place results when no places are nearby", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      # Far-away coordinates; no places in DB near there
      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      html = wait_for_place_search(view)

      # No place list shown
      refute html =~ "Nearby Places"
    end

    test "invalid locate payload does not crash", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      html = render_hook(view, "locate", %{lat: "bad", lon: "data", accuracy: "oops"})

      assert html =~ "New Check-in"
    end

    test "select_place event marks a place as selected", %{conn: conn} do
      place_fixture(%{
        name: "Clicked Place",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})

      # Select the first result (index 0)
      render_click(view, "select_place", %{"index" => "0"})
      html = render(view)

      assert html =~ "Clicked Place"
      assert html =~ "Selected:"
    end

    test "invalid select_place index does not crash", %{conn: conn} do
      place_fixture(%{
        name: "Safe Place",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})

      html = render_click(view, "select_place", %{"index" => "not-an-int"})

      refute html =~ "Selected:"
    end
  end

  # ── Locate with mocked Overpass ───────────────────────────────────────────────

  describe "locate with mocked Overpass" do
    setup :register_and_log_in_person

    # Locates the person at an empty spot, answers the OSM search with `stub`,
    # and waits for the search to finish.
    defp locate_with(conn, stub) do
      Req.Test.stub(:overpass, stub)
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      wait_for_place_search(view)
      view
    end

    test "OSM returns places — shows them after task completes", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 42,
              "lat" => 40.001,
              "lon" => -105.001,
              "tags" => %{"name" => "Test OSM Cafe", "amenity" => "cafe"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 100.0})
      html = wait_for_place_search(view)

      assert html =~ "Test OSM Cafe"
      refute html =~ "loading-spinner"
    end

    test "OSM result with an English name shows it first and saves the local name", %{
      conn: conn,
      person: person
    } do
      People.set_person_role(person, :owner)

      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 77,
              "lat" => 40.001,
              "lon" => -105.001,
              "tags" => %{"name" => "Staroměstské náměstí", "name:en" => "Old Town Square"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 100.0})
      html = wait_for_place_search(view)

      assert html =~
               ~r|Old Town Square</span>\s*<span class="text-base-content/60">\(Staroměstské náměstí\)|

      html = render_click(view, "select_place", %{"index" => "0"})
      assert html =~ ~r|Selected:\s*<strong>\s*<span class="font-medium">Old Town Square</span>|

      view
      |> form("#checkin-form",
        checkin: %{starts_at_local: "2026-02-26T10:00", starts_tz: "America/New_York"}
      )
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_publish", %{})

      assert %{name: "Staroměstské náměstí"} = Revix.Places.get_local_place_by_osm(:node, 77)
    end

    test "OSM returns empty — shows no-results message after loading", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      html = wait_for_place_search(view)

      assert html =~ "No places found nearby"
      refute html =~ "loading-spinner"
    end

    @tag :capture_log
    test "OSM returns HTTP error — DB results still shown, spinner gone", %{conn: conn} do
      place =
        place_fixture(%{
          name: "DB Only Place",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      Req.Test.stub(:overpass, fn conn ->
        Plug.Conn.send_resp(conn, 429, "Too Many Requests")
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      html = wait_for_place_search(view)

      assert html =~ place.name
      refute html =~ "loading-spinner"
    end

    @tag :capture_log
    test "OSM transport error — LiveView survives, spinner gone", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.transport_error(conn, :timeout)
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      html = wait_for_place_search(view)

      refute html =~ "loading-spinner"
    end

    test "a person who can't add places is pointed to Places when nothing is found", %{
      conn: conn
    } do
      view = locate_with(conn, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)

      assert has_element?(view, "#place-search-empty #places-fallback a[href='/places']")
      assert has_element?(view, "#place-search-empty", "Only contributors can add new places")
      refute has_element?(view, "#place-search-empty", "administrators")
    end

    @tag :capture_log
    test "a person who can't add places is pointed to Places when the search fails", %{
      conn: conn
    } do
      view = locate_with(conn, &Req.Test.transport_error(&1, :timeout))

      assert has_element?(view, "#place-search-error #places-fallback a[href='/places']")
      refute has_element?(view, "#place-search-error", "manually")
    end

    test "a contributor is offered manual entry instead of Places when nothing is found", %{
      conn: conn,
      person: person
    } do
      People.set_person_role(person, :contributor)
      view = locate_with(conn, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)

      assert has_element?(view, "#place-search-empty", "Add it below")
      refute has_element?(view, "#places-fallback")
      assert has_element?(view, "#place_manual_name")
    end

    @tag :capture_log
    test "a contributor is told to enter the place manually when the search fails", %{
      conn: conn,
      person: person
    } do
      People.set_person_role(person, :contributor)
      view = locate_with(conn, &Req.Test.transport_error(&1, :timeout))

      assert has_element?(view, "#place-search-error", "enter the place manually")
      refute has_element?(view, "#places-fallback")
    end

    test "spinner is shown immediately after locate before OSM completes", %{conn: conn} do
      # Stub is required but we capture intermediate state right after render_hook
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      # render_hook returns HTML of the current render (before task handle_info)
      html = render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})

      assert html =~ "loading-spinner"
      refute html =~ "No places found nearby"
    end

    test "ignores stale task messages from unrelated refs", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})

      stale_ref = make_ref()
      send(view.pid, {stale_ref, {:osm_results, [], []}})
      send(view.pid, {:DOWN, stale_ref, :process, self(), :normal})

      html_done = wait_for_place_search(view)
      refute html_done =~ "loading-spinner"
    end

    test "logs abnormal task exits but not normal ones", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      log =
        capture_log(fn ->
          send(view.pid, {:DOWN, make_ref(), :process, self(), :boom})
          render(view)
        end)

      assert log =~ "task exited: :boom"

      log =
        capture_log(fn ->
          send(view.pid, {:DOWN, make_ref(), :process, self(), :normal})
          render(view)
        end)

      refute log =~ "task exited"
    end
  end

  # ── set_defaults event ───────────────────────────────────────────────────────

  describe "set_defaults event" do
    setup :register_and_log_in_person

    test "prefills starts_at_local and starts_tz in form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      render_hook(view, "set_defaults", %{
        local_datetime: "2026-02-26T14:00",
        timezone: "America/Chicago"
      })

      html = render(view)
      assert html =~ "2026-02-26T14:00"
    end
  end

  # ── Companion management ─────────────────────────────────────────────────────

  describe "companion management" do
    setup :register_and_log_in_person

    test "search_companions returns matching people", %{conn: conn} do
      other = person_fixture()

      {:ok, other} =
        Revix.People.update_person_display_name(other, %{display_name: "AliceSearch"})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      html = render_change(view, "search_companions", %{companion_query: "AliceSearch"})

      assert html =~ other.display_name
    end

    test "search_companions returns empty for blank query", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      html = render_change(view, "search_companions", %{companion_query: ""})

      # No suggestions list
      refute html =~ "add_companion"
    end

    test "add_companion adds person chip to pending list", %{conn: conn} do
      other = person_fixture()

      {:ok, other} =
        Revix.People.update_person_display_name(other, %{display_name: "BobCompanion"})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      # Search to load into companion_results
      render_change(view, "search_companions", %{companion_query: "BobCompanion"})

      render_click(view, "add_companion", %{"uri" => other.uri})
      html = render(view)

      assert html =~ other.display_name
    end

    test "add_companion is idempotent — no duplicates", %{conn: conn} do
      other = person_fixture()

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      render_change(view, "search_companions", %{companion_query: "Carol"})
      render_click(view, "add_companion", %{"uri" => other.uri})
      render_click(view, "add_companion", %{"uri" => other.uri})

      html = render(view)
      # Only one chip for Carol
      count = html |> String.split("remove_companion") |> length()
      # 1 occurrence + 1 split = 2 parts means exactly 1 remove button
      assert count == 2
    end

    test "remove_companion removes person from pending list", %{conn: conn} do
      other = person_fixture(%{display_name: "Dave"})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      render_change(view, "search_companions", %{companion_query: "Dave"})
      render_click(view, "add_companion", %{"uri" => other.uri})
      render_click(view, "remove_companion", %{"uri" => other.uri})

      html = render(view)
      refute html =~ "remove_companion"
    end

    test "cannot add self as companion", %{conn: conn, person: person} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      render_click(view, "add_companion", %{"uri" => person.uri})

      html = render(view)
      # No companion chips should appear
      refute html =~ "remove_companion"
    end
  end

  # ── Checkin creation ─────────────────────────────────────────────────────────

  describe "submit event — checkin creation" do
    setup :register_and_log_in_person

    setup do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    test "creates checkin with an existing DB place", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      view
      |> form("#checkin-form",
        checkin: %{
          starts_at_local: "2026-02-26T10:00",
          starts_tz: "America/New_York",
          content: "Great visit!"
        }
      )
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: path}}} = render_click(view, "confirm_publish", %{})
      assert {^path, %{"info" => "Check-in published."}} = assert_redirect(view)

      # Verify checkin was created in DB
      checkins = Revix.Entries.get_local_checkins_for_place(place)
      assert length(checkins) == 1
      assert hd(checkins).place_uri == place.uri

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => hd(checkins).id, "activity_type" => "Create"}
      )
    end

    test "creates checkin with the chosen visibility", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      render_click(view, "select_manual", %{})

      render_submit(view, "submit", %{
        "checkin" => %{
          "starts_at_local" => "2026-02-26T10:00",
          "starts_tz" => "America/New_York",
          "content" => "Hidden gem",
          "visibility" => "private"
        },
        "place_manual" => %{
          "name" => "Secret Cafe",
          "latitude" => "40.0",
          "longitude" => "-105.0"
        },
        "action" => "publish"
      })

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_publish", %{})

      [checkin] = Revix.Repo.all(Revix.Entries.Entry)
      assert checkin.visibility == :private
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "creates checkin with new manual place for owner", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      render_click(view, "select_manual", %{})

      view
      |> form("#checkin-form",
        checkin: %{
          starts_at_local: "2026-02-26T10:00",
          starts_tz: "America/New_York"
        },
        place_manual: %{
          name: "My Cafe",
          latitude: "40.0",
          longitude: "-105.0"
        }
      )
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_publish", %{})

      places = Revix.Repo.all(Revix.Places.Place)
      place = Enum.find(places, &(&1.name == "My Cafe"))
      assert place != nil

      checkins = Revix.Entries.get_local_checkins_for_place(place)
      assert length(checkins) == 1
    end

    test "non-owner cannot switch to manual place mode", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      # select_manual is ignored for non-owners; place_mode stays :none
      render_click(view, "select_manual", %{})

      # Submitting without a place selected shows "no place" error
      html =
        view
        |> form("#checkin-form",
          checkin: %{starts_at_local: "2026-02-26T10:00", starts_tz: "America/New_York"}
        )
        |> render_submit()

      assert html =~ "New Check-in"
    end

    test "companions are persisted atomically with checkin", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})
      other = person_fixture(%{display_name: "Eve"})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      render_change(view, "search_companions", %{companion_query: "Eve"})
      render_click(view, "add_companion", %{"uri" => other.uri})

      view
      |> form("#checkin-form",
        checkin: %{
          starts_at_local: "2026-02-26T10:00",
          starts_tz: "America/New_York"
        }
      )
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_publish", %{})

      checkins = Revix.Entries.get_local_checkins_for_place(place)
      assert length(checkins) == 1
      checkin = hd(checkins)
      assert EntryPeople.companion_of?(other.uri, checkin.uri)
    end

    test "re-renders form with errors when no place is selected", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      html =
        view
        |> form("#checkin-form",
          checkin: %{starts_at_local: "2026-02-26T10:00", starts_tz: "America/New_York"}
        )
        |> render_submit()

      assert html =~ "New Check-in"
    end

    test "re-renders form with errors when checkin data is invalid", %{conn: conn} do
      place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      # Submit without required starts_at_local (use UTC as valid tz to pass select validation)
      html =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: "", starts_tz: "UTC"})
        |> render_submit()

      assert html =~ "New Check-in"
    end
  end

  # ── Upload UI ────────────────────────────────────────────────────────────────

  describe "file upload" do
    setup :register_and_log_in_person

    test "cancel_upload removes pending entry", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      upload =
        file_input(view, "#checkin-form", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "test.jpg",
            content: :binary.copy(<<0>>, 100),
            size: 100,
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "test.jpg")
      html = render(view)
      assert html =~ "test.jpg"

      # Extract the ref from the upload struct and cancel
      [%{"ref" => ref}] = upload.entries
      render_click(view, "cancel_upload", %{"ref" => ref})
      html = render(view)
      refute html =~ "test.jpg"
    end
  end

  # ── Image upload enhancements ─────────────────────────────────────────────────

  describe "image upload enhancements" do
    setup :register_and_log_in_person

    defp add_upload_entry(view, name) do
      upload =
        file_input(view, "#checkin-form", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: name,
            content: :binary.copy(<<0>>, 100),
            size: 100,
            type: "image/jpeg"
          }
        ])

      render_upload(upload, name)
      upload
    end

    test "update_caption stores caption for a pending upload entry", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      upload = add_upload_entry(view, "photo.jpg")
      [%{"ref" => ref}] = upload.entries

      render_hook(view, "update_caption", %{
        "_target" => ["photo_caption", ref],
        "photo_caption" => %{ref => "A great photo"}
      })

      html = render(view)
      assert html =~ "A great photo"
    end

    test "update_caption persists across re-renders", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      upload = add_upload_entry(view, "photo.jpg")
      [%{"ref" => ref}] = upload.entries

      render_hook(view, "update_caption", %{
        "_target" => ["photo_caption", ref],
        "photo_caption" => %{ref => "My caption"}
      })

      # Trigger a re-render (validate event) and check caption is still in the input
      render_change(view, "validate", %{"checkin" => %{"content" => "test"}})
      html = render(view)
      assert html =~ "My caption"
    end

    test "reorder_images stores the new ref order in assigns", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      upload_a = add_upload_entry(view, "a.jpg")
      upload_b = add_upload_entry(view, "b.jpg")

      [%{"ref" => ref_a}] = upload_a.entries
      [%{"ref" => ref_b}] = upload_b.entries

      # Reorder: b before a (order items are now objects, matching the JS hook format)
      render_hook(view, "reorder_images", %{"order" => [%{"ref" => ref_b}, %{"ref" => ref_a}]})

      assert :sys.get_state(view.pid).socket.assigns.upload_order == [ref_b, ref_a]
    end

    test "cancel_upload removes caption and order entry for that ref", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      keep_upload = add_upload_entry(view, "keep.jpg")
      drop_upload = add_upload_entry(view, "drop.jpg")

      [%{"ref" => keep_ref}] = keep_upload.entries
      [%{"ref" => drop_ref}] = drop_upload.entries

      # Set a caption for both and establish an order
      render_hook(view, "update_caption", %{
        "_target" => ["photo_caption", keep_ref],
        "photo_caption" => %{keep_ref => "Keep this"}
      })

      render_hook(view, "update_caption", %{
        "_target" => ["photo_caption", drop_ref],
        "photo_caption" => %{drop_ref => "Drop this"}
      })

      render_hook(view, "reorder_images", %{
        "order" => [%{"ref" => keep_ref}, %{"ref" => drop_ref}]
      })

      # Cancel the second entry
      render_click(view, "cancel_upload", %{"ref" => drop_ref})

      html = render(view)
      assert html =~ "keep.jpg"
      refute html =~ "drop.jpg"

      assigns = :sys.get_state(view.pid).socket.assigns
      assert Map.has_key?(assigns.upload_captions, keep_ref)
      refute Map.has_key?(assigns.upload_captions, drop_ref)
      refute drop_ref in assigns.upload_order
    end

    test "update_alt stores alt text for a pending upload entry", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      upload = add_upload_entry(view, "alt_photo.jpg")
      [%{"ref" => ref}] = upload.entries

      render_hook(view, "update_alt", %{
        "_target" => ["photo_alt", ref],
        "photo_alt" => %{ref => "A sunset photo"}
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert get_in(assigns, [:upload_captions, ref, :alt]) == "A sunset photo"
    end

    test "thumbnail container and caption input are rendered for each entry", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      _upload = add_upload_entry(view, "photo.jpg")

      html = render(view)
      # Upload entries container with hook
      assert html =~ ~s(id="upload-entries-new")
      assert html =~ ~s(phx-hook="ImageSort")
      # Caption input is rendered
      assert html =~ ~s(phx-change="update_caption")
      assert html =~ "Optional caption"
      # Drag handle icon
      assert html =~ "hero-bars-3"
    end
  end

  # ── Datetime window rule ─────────────────────────────────────────────────────

  describe "datetime window rule — new checkin" do
    setup :register_and_log_in_person

    setup do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    defp recent_local_datetime do
      NaiveDateTime.utc_now(:second)
      |> NaiveDateTime.add(-30, :minute)
      |> NaiveDateTime.to_iso8601()
      |> String.slice(0, 16)
    end

    test "non-owner: rejects future datetime with validation error", %{conn: conn} do
      place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      future =
        NaiveDateTime.utc_now(:second)
        |> NaiveDateTime.add(3600, :second)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      html =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: future, starts_tz: "Etc/UTC"})
        |> render_submit()

      assert html =~ "must be in the past"
      refute Revix.Entries.get_local_checkins_for_place(place) != []
    end

    test "non-owner: rejects datetime older than lookback window", %{conn: conn} do
      _place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      lookback = Application.get_env(:revix, :entry)[:checkin_lookback_hours] || 24

      too_old =
        NaiveDateTime.utc_now(:second)
        |> NaiveDateTime.add(-(lookback + 1), :hour)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      html =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: too_old, starts_tz: "Etc/UTC"})
        |> render_submit()

      assert html =~ "must be within the last #{lookback} hours"
    end

    test "non-owner: accepts datetime within the lookback window", %{conn: conn} do
      place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      {:error, {:redirect, %{to: _path}}} =
        view
        |> form("#checkin-form",
          checkin: %{starts_at_local: recent_local_datetime(), starts_tz: "Etc/UTC"}
        )
        |> render_submit()
    end

    test "owner: accepts future datetime", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      future =
        NaiveDateTime.utc_now(:second)
        |> NaiveDateTime.add(3600, :second)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      {:error, {:redirect, %{to: _path}}} =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: future, starts_tz: "Etc/UTC"})
        |> render_submit()
    end

    test "non-owner: datetime and timezone fields are visible on new checkin form", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/checkins/new")
      assert html =~ "Date and Time"
      assert html =~ "Time Zone"
    end
  end

  # ── Issue 1: owner manual entry without locate ────────────────────────────────

  describe "owner manual entry without locate" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :owner)
      :ok
    end

    test "owner can create checkin with manual place without clicking Locate me", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      {:error, {:redirect, %{to: _path}}} =
        view
        |> form("#checkin-form",
          checkin: %{starts_at_local: "2026-05-06T10:00", starts_tz: "America/Denver"},
          place_manual: %{name: "Hidden Gem", latitude: "40.1", longitude: "-105.1"}
        )
        |> render_submit()

      places = Revix.Repo.all(Revix.Places.Place)
      assert Enum.any?(places, &(&1.name == "Hidden Gem"))
    end

    test "non-owner cannot create a place via manual params fallback", %{conn: _conn} do
      %{conn: conn} = register_and_log_in_person(%{conn: Phoenix.ConnTest.build_conn()})
      {:ok, view, _html} = live(conn, ~p"/checkins/new")

      # Non-owners don't see the place_manual fields so we submit the event directly
      html =
        render_submit(view, "submit", %{
          "checkin" => %{"starts_at_local" => "2026-05-06T10:00", "starts_tz" => "UTC"},
          "place_manual" => %{
            "name" => "Sneaky Place",
            "latitude" => "40.0",
            "longitude" => "-105.0"
          }
        })

      assert html =~ "New Check-in"
      places = Revix.Repo.all(Revix.Places.Place)
      refute Enum.any?(places, &(&1.name == "Sneaky Place"))
    end
  end

  # ── Issue 2: lat/lon pre-population from geolocation ─────────────────────────

  describe "lat/lon pre-population from geolocation" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :owner)
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    test "locate pre-populates lat/lon into place_changeset when fields are empty", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 40.5, lon: -105.5, accuracy: 10.0})

      changeset = :sys.get_state(view.pid).socket.assigns.place_changeset
      assert changeset.changes[:latitude] == 40.5
      assert changeset.changes[:longitude] == -105.5
    end

    test "locate does not overwrite existing lat/lon values", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_change(view, "validate", %{
        "checkin" => %{},
        "place_manual" => %{"latitude" => "51.0", "longitude" => ""}
      })

      render_hook(view, "locate", %{lat: 40.5, lon: -105.5, accuracy: 10.0})

      changeset = :sys.get_state(view.pid).socket.assigns.place_changeset
      assert changeset.changes[:latitude] == 51.0
    end
  end

  # ── Issue 3: place_changeset survives re-render ───────────────────────────────

  describe "place changeset persisted across re-renders" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :owner)

      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 99,
              "lat" => 40.001,
              "lon" => -105.001,
              "tags" => %{"name" => "OSM Result", "amenity" => "cafe"}
            }
          ]
        })
      end)

      :ok
    end

    test "manual lat/lon values survive OSM results arriving", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      # First fire locate to trigger the async OSM task
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 5.0})

      # Simulate user typing manual coordinates before OSM finishes
      render_change(view, "validate", %{
        "checkin" => %{},
        "place_manual" => %{"name" => "My Spot", "latitude" => "40.0", "longitude" => "-105.0"}
      })

      # Wait for OSM task to complete (triggers handle_info re-render)
      _html = wait_for_place_search(view)

      changeset = :sys.get_state(view.pid).socket.assigns.place_changeset
      assert changeset.changes[:latitude] == 40.0
    end

    test "name is preserved when locate fires before lat/lon is typed", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_change(view, "validate", %{
        "checkin" => %{},
        "place_manual" => %{"name" => "My Coffee Shop", "latitude" => "", "longitude" => ""}
      })

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 5.0})

      changeset = :sys.get_state(view.pid).socket.assigns.place_changeset
      assert changeset.changes[:name] == "My Coffee Shop"
      assert changeset.changes[:latitude] == 40.0
    end

    test "name and pre-typed lat/lon are both preserved when locate fires", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_change(view, "validate", %{
        "checkin" => %{},
        "place_manual" => %{"name" => "My Spot", "latitude" => "40.0", "longitude" => "-105.0"}
      })

      render_hook(view, "locate", %{lat: 41.0, lon: -106.0, accuracy: 5.0})

      changeset = :sys.get_state(view.pid).socket.assigns.place_changeset
      assert changeset.changes[:name] == "My Spot"
      assert changeset.changes[:latitude] == 40.0
    end
  end

  # ── Issue 4: selection preserved when OSM results arrive late ─────────────────

  describe "place selection preserved on late OSM results" do
    setup :register_and_log_in_person

    test "selection survives when selected place still present in merged results", %{conn: conn} do
      place =
        place_fixture(%{
          name: "Steady Place",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      _html = wait_for_place_search(view)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.place_mode == :selected
      assert assigns.selected_place.name == place.name
    end

    test "selection is cleared when selected place no longer appears in merged results", %{
      conn: conn
    } do
      # Place is far away — won't appear in a tight-radius search around 0,0
      place_fixture(%{
        name: "Far Away Place",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      # First locate near Colorado to pick up the place; user selects it
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      # Now simulate a second locate at a different location with no nearby places;
      # the OSM task arrives with an empty merge — selected place is gone
      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      _html = wait_for_place_search(view)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.place_mode == :none
      assert assigns.selected_place == nil
    end

    test "an OSM selection is cleared when later results hold another element type with its id",
         %{conn: conn} do
      {:ok, calls} = Agent.start_link(fn -> 0 end)

      Req.Test.stub(:overpass, fn conn ->
        type = if Agent.get_and_update(calls, &{&1, &1 + 1}) == 0, do: "node", else: "way"

        element = %{
          "type" => type,
          "id" => 42,
          "lat" => 0.0,
          "lon" => 0.0,
          "center" => %{"lat" => 0.0, "lon" => 0.0},
          "tags" => %{"name" => "Corner Cafe", "amenity" => "cafe"}
        }

        Req.Test.json(conn, %{"elements" => [element]})
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      wait_for_place_search(view)
      render_click(view, "select_place", %{"index" => "0"})

      assert %{source: :osm, osm_type: :node, osm_id: 42} =
               :sys.get_state(view.pid).socket.assigns.selected_place

      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      wait_for_place_search(view)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.place_mode == :none
      assert assigns.selected_place == nil
    end

    test "late results leave a manual place entry and its collapsed list alone", %{
      conn: conn,
      person: person
    } do
      People.set_person_role(person, :owner)
      test_pid = self()
      blocker = make_ref()

      Req.Test.stub(:overpass, fn conn ->
        send(test_pid, {blocker, self()})

        receive do
          {:proceed, ^blocker} -> :ok
        after
          5000 -> :ok
        end

        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 0.0, lon: 0.0, accuracy: 5.0})
      assert_receive {^blocker, osm_pid}, 5000
      render_click(view, "select_manual", %{})

      send(osm_pid, {:proceed, blocker})
      wait_for_place_search(view)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.place_mode == :manual
      assert assigns.place_list_open == false
    end

    test "DB selection stays first when a full page of closer OSM results arrives", %{
      conn: conn
    } do
      limit = Application.get_env(:revix, :places)[:nearby_result_limit] || 20

      # Place is within locate radius (~150 m at this latitude) but further than the OSM results
      place =
        place_fixture(%{
          name: "DB Place Beyond Limit",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.00135}, srid: 4326}
        })

      test_pid = self()
      blocker = make_ref()

      # Stub blocks until the test releases it, ensuring the DB place is still at index 0
      # in place_results when select_place fires (OSM results haven't arrived yet).
      Req.Test.stub(:overpass, fn conn ->
        send(test_pid, {blocker, self()})

        receive do
          {:proceed, ^blocker} -> :ok
        after
          5000 -> :ok
        end

        elements =
          for i <- 1..limit do
            %{
              "type" => "node",
              "id" => i,
              "lat" => 40.0,
              "lon" => -105.0,
              "tags" => %{"name" => "OSM Place #{i}", "amenity" => "cafe"}
            }
          end

        Req.Test.json(conn, %{"elements" => elements})
      end)

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 50.0})

      # OSM stub is now blocked — place_results contains only the DB place
      assert_receive {^blocker, osm_pid}, 5000
      render_click(view, "select_place", %{"index" => "0"})

      # Release the OSM stub to return `limit` closer results; DB places come first,
      # so the DB place stays in the list ahead of them
      send(osm_pid, {:proceed, blocker})
      _html = wait_for_place_search(view)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.place_mode == :selected
      assert assigns.selected_place.id == place.id
      assert hd(assigns.place_results).id == place.id
    end
  end

  # ── Issue 5: result limit ─────────────────────────────────────────────────────

  describe "nearby result limit" do
    test "merge_place_results honours nearby_result_limit config" do
      limit = Application.get_env(:revix, :places)[:nearby_result_limit] || 20

      osm_results =
        for i <- 1..30 do
          %{
            source: :osm,
            name: "Place #{i}",
            lat: 40.0,
            lon: -105.0,
            distance: i * 10.0,
            osm_type: :node,
            osm_id: i
          }
        end

      merged = Revix.Places.merge_place_results([], osm_results)
      assert length(merged) == limit
    end
  end

  # ── Issue 6: collapse / expand place list ────────────────────────────────────

  describe "place list collapse and expand" do
    setup :register_and_log_in_person

    setup do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    test "selecting a place collapses the list", %{conn: conn} do
      place_fixture(%{
        name: "Collapsible Cafe",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})

      render_click(view, "select_place", %{"index" => "0"})
      html = render(view)

      assert :sys.get_state(view.pid).socket.assigns.place_list_open == false
      assert html =~ "Collapsible Cafe"
      refute html =~ "phx-value-index"
    end

    test "toggle_place_list re-expands the list", %{conn: conn} do
      place_fixture(%{
        name: "Expandable Spot",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      render_click(view, "toggle_place_list", %{})
      html = render(view)

      assert :sys.get_state(view.pid).socket.assigns.place_list_open == true
      assert html =~ "phx-value-index"
    end

    test "toggle_place_list collapses an open list", %{conn: conn} do
      place_fixture(%{
        name: "Togglable Tavern",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})

      render_click(view, "toggle_place_list", %{})

      assert :sys.get_state(view.pid).socket.assigns.place_list_open == false
    end

    test "re-locating after collapse re-opens the list", %{conn: conn} do
      place_fixture(%{
        name: "Re-locate Roastery",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})

      assert :sys.get_state(view.pid).socket.assigns.place_list_open == true

      render_click(view, "toggle_place_list", %{})
      assert :sys.get_state(view.pid).socket.assigns.place_list_open == false

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      assert :sys.get_state(view.pid).socket.assigns.place_list_open == true
    end

    test "selecting 'Enter manually' collapses the list", %{conn: conn, person: person} do
      Revix.People.set_person_role(person, :owner)

      place_fixture(%{
        name: "Manual Entry Cafe",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
      })

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})

      assert :sys.get_state(view.pid).socket.assigns.place_list_open == true

      render_click(view, "select_manual", %{})

      assert :sys.get_state(view.pid).socket.assigns.place_list_open == false
      assert :sys.get_state(view.pid).socket.assigns.place_mode == :manual
    end
  end

  # ── consume_uploads failure path ─────────────────────────────────────────────

  describe "consume_uploads skips images that fail validation" do
    setup :register_and_log_in_person

    setup do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    # waffle_ecto logs validation failures at :error level — suppress to keep output clean
    @tag :capture_log
    test "checkin is created even when uploaded file fails image validation", %{
      conn: conn,
      person: person
    } do
      People.set_person_role(person, :owner)
      place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render_click(view, "select_place", %{"index" => "0"})

      # Upload a file whose bytes are not a valid image (null bytes fail magic-byte check)
      upload =
        file_input(view, "#checkin-form", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "bad.jpg",
            content: :binary.copy(<<0>>, 100),
            size: 100,
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "bad.jpg", 100)

      # Submitting the checkin should succeed even though the image is skipped
      view
      |> form("#checkin-form",
        checkin: %{starts_at_local: "2026-02-26T10:00", starts_tz: "Etc/UTC"}
      )
      |> render_submit(%{action: "publish"})

      assert {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_publish", %{})

      checkins = Revix.Entries.get_local_checkins_for_place(place)
      assert length(checkins) == 1
      # No images attached because the file failed validation and was skipped
      assert Revix.Media.get_images_for_entry(hd(checkins).id) == []
    end
  end

  # ── Contributor role ──────────────────────────────────────────────────────────

  describe "contributor role" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      :ok
    end

    test "sees manual place entry option after locate", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      html = render(view)

      assert html =~ "Enter manually..."
    end

    test "can switch to manual place mode", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render(view)
      render_click(view, "select_manual", %{})

      assert :sys.get_state(view.pid).socket.assigns.place_mode == :manual
    end

    test "can create checkin with manual place", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "select_manual", %{})

      recent = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.to_naive()
      starts_at_str = NaiveDateTime.to_iso8601(recent) |> String.slice(0, 16)

      view
      |> form("#checkin-form",
        checkin: %{
          starts_at_local: starts_at_str,
          starts_tz: "Etc/UTC"
        },
        place_manual: %{
          name: "Contributor Cafe",
          latitude: "40.0",
          longitude: "-105.0"
        }
      )
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_publish", %{})

      places = Revix.Repo.all(Revix.Places.Place)
      place = Enum.find(places, &(&1.name == "Contributor Cafe"))
      assert place != nil

      checkins = Revix.Entries.get_local_checkins_for_place(place)
      assert length(checkins) == 1
    end

    test "lat/lon fields are rendered readonly", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)

      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 10.0})
      render(view)
      html = render_click(view, "select_manual", %{})

      assert html =~ ~r/name="place_manual\[latitude\]"[^>]*readonly/
      assert html =~ ~r/name="place_manual\[longitude\]"[^>]*readonly/
    end
  end

  # ── Contributor place search (OSM failures and loading) ─────────────────────

  describe "contributor place search" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      :ok
    end

    @tag :capture_log
    test "an OSM failure shows an explicit error and keeps DB results", %{conn: conn} do
      place =
        place_fixture(%{
          name: "DB Only Place",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 504, "Gateway Timeout") end)

      view = mount_and_locate(conn)
      html = wait_for_place_search(view)

      assert html =~ place.name
      assert html =~ "reach OpenStreetMap"
      refute html =~ "No places found nearby"
    end

    test "a successful empty search says no places were found", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)

      view = mount_and_locate(conn)
      html = wait_for_place_search(view)

      assert html =~ "No places found nearby"
      refute html =~ "reach OpenStreetMap"
    end

    @tag :capture_log
    test "the OSM error clears when a later search succeeds", %{conn: conn} do
      fail? = :atomics.new(1, [])
      :atomics.put(fail?, 1, 1)

      Req.Test.stub(:overpass, fn conn ->
        respond_or_fail(conn, :atomics.get(fail?, 1), [cafe_node()])
      end)

      view = mount_and_locate(conn)
      assert wait_for_place_search(view) =~ "reach OpenStreetMap"

      :atomics.put(fail?, 1, 0)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 30.0})
      html = wait_for_text(view, "Corner Cafe")

      assert html =~ "Corner Cafe"
      assert html =~ ~r/— \d+ m</
      refute html =~ "reach OpenStreetMap"
    end

    test "manual place fields stay hidden while the search is loading", %{conn: conn} do
      stub_blocking_overpass([])

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      html = render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 30.0})

      assert html =~ "loading-spinner"
      refute html =~ "place_manual[name]"

      release_overpass()
      html = wait_for_place_search(view)

      assert html =~ "No places found nearby"
      assert html =~ "place_manual[name]"
    end

    test "submitting manual place params while the search is loading is rejected", %{
      conn: conn
    } do
      stub_blocking_overpass([cafe_node()])

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 30.0})

      html =
        render_submit(view, "submit", %{
          "action" => "publish",
          "checkin" => checkin_params(),
          "place_manual" => %{
            "name" => "Corner Cafe",
            "latitude" => "40.0",
            "longitude" => "-105.0"
          }
        })

      assert html =~ "Still searching for nearby places"
      refute has_element?(view, "dialog")
      render_click(view, "confirm_publish", %{})
      assert Revix.Repo.aggregate(Revix.Places.Place, :count) == 0
      assert Revix.Repo.aggregate(Revix.Entries.Entry, :count) == 0

      release_overpass()
      render(view)
    end

    test "a selected OSM node is saved with its OSM type, ID, and coordinates", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => [cafe_node()]}) end)

      view = mount_and_locate(conn)
      assert wait_for_place_search(view) =~ "Corner Cafe"

      render_click(view, "select_place", %{"index" => "0"})
      render_submit(view, "submit", %{"action" => "publish", "checkin" => checkin_params()})
      {:error, {:redirect, _}} = render_click(view, "confirm_publish", %{})

      place = Revix.Places.get_local_place_by_osm(:node, 701)
      assert %{osm_type: :node, osm_id: 701} = place
      assert place.coordinates.coordinates == {-105.0013, 40.0012}
    end

    test "a selected OSM node is saved with OSM data from a draft", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => [cafe_node()]}) end)

      view = mount_and_locate(conn)
      wait_for_place_search(view)

      render_click(view, "select_place", %{"index" => "0"})
      {:error, {:redirect, _}} = render_submit(view, "submit", %{"checkin" => checkin_params()})

      assert %{osm_type: :node, osm_id: 701} = Revix.Places.get_local_place_by_osm(:node, 701)
    end

    @tag :capture_log
    test "a manual place can still be entered after an OSM failure", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 504, "Gateway Timeout") end)

      view = mount_and_locate(conn)
      html = wait_for_place_search(view)

      assert html =~ "reach OpenStreetMap"
      refute html =~ "No places found nearby"
      assert html =~ "place_manual[name]"

      render_submit(view, "submit", %{
        "action" => "publish",
        "checkin" => checkin_params(),
        "place_manual" => %{
          "name" => "Corner Cafe",
          "latitude" => "40.0",
          "longitude" => "-105.0"
        }
      })

      {:error, {:redirect, _}} = render_click(view, "confirm_publish", %{})

      assert [%{name: "Corner Cafe", osm_type: nil}] = Revix.Repo.all(Revix.Places.Place)
    end
  end

  # ── View button ──────────────────────────────────────────────────────────────

  describe "view button" do
    setup :register_and_log_in_person

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      :ok
    end

    test "shows a View submit button", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => []}) end)
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      assert has_element?(view, ~s(#checkin-form button[name="action"][value="view"]))
    end

    test "View creates a draft and redirects to its show page", %{conn: conn, scope: scope} do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => [cafe_node()]}) end)

      view = mount_and_locate(conn)
      wait_for_place_search(view)
      render_click(view, "select_place", %{"index" => "0"})

      {:error, {:redirect, %{to: path}}} =
        render_submit(view, "submit", %{"action" => "view", "checkin" => checkin_params()})

      [entry] = Revix.Repo.all(Revix.Entries.Entry)
      {:ok, checkin} = Revix.Entries.get_local_checkin(entry.id, scope)
      assert is_nil(checkin.published_at_utc)
      assert path == RevixWeb.CanonicalRoutes.checkin_path(checkin.id)
      assert {^path, %{"info" => "Draft saved."}} = assert_redirect(view)
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "Save as Draft still redirects to the edit page", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn -> Req.Test.json(conn, %{"elements" => [cafe_node()]}) end)

      view = mount_and_locate(conn)
      wait_for_place_search(view)
      render_click(view, "select_place", %{"index" => "0"})

      {:error, {:redirect, %{to: path}}} =
        render_submit(view, "submit", %{"action" => "draft", "checkin" => checkin_params()})

      [entry] = Revix.Repo.all(Revix.Entries.Entry)
      assert path == ~p"/checkins/#{entry.id}/edit"
    end

    test "View while the place search is loading is rejected", %{conn: conn} do
      stub_blocking_overpass([cafe_node()])

      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      Req.Test.allow(:overpass, self(), view.pid)
      render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 30.0})

      html =
        render_submit(view, "submit", %{
          "action" => "view",
          "checkin" => checkin_params(),
          "place_manual" => %{"name" => "Corner Cafe"}
        })

      assert html =~ "Still searching for nearby places"
      assert Revix.Repo.aggregate(Revix.Entries.Entry, :count) == 0

      release_overpass()
      render(view)
    end
  end

  defp mount_and_locate(conn) do
    {:ok, view, _html} = live(conn, ~p"/checkins/new")
    Req.Test.allow(:overpass, self(), view.pid)
    render_hook(view, "locate", %{lat: 40.0, lon: -105.0, accuracy: 30.0})
    view
  end

  defp cafe_node do
    %{
      "type" => "node",
      "id" => 701,
      "lat" => 40.0012,
      "lon" => -105.0013,
      "tags" => %{"name" => "Corner Cafe", "amenity" => "cafe"}
    }
  end

  defp checkin_params do
    now = DateTime.utc_now() |> DateTime.to_naive() |> NaiveDateTime.to_iso8601()
    %{"starts_at_local" => String.slice(now, 0, 16), "starts_tz" => "UTC"}
  end

  defp respond_or_fail(conn, 1, _elements), do: Plug.Conn.send_resp(conn, 504, "Gateway Timeout")
  defp respond_or_fail(conn, _, elements), do: Req.Test.json(conn, %{"elements" => elements})

  # Holds the Overpass response until release_overpass/0, so tests can act
  # while the LiveView's search task is still in flight.
  defp stub_blocking_overpass(elements) do
    test_pid = self()

    Req.Test.stub(:overpass, fn conn ->
      send(test_pid, {:overpass_waiting, self()})

      receive do
        :release -> :ok
      after
        2_000 -> :ok
      end

      Req.Test.json(conn, %{"elements" => elements})
    end)
  end

  defp release_overpass do
    assert_receive {:overpass_waiting, stub_pid}, 1_000
    send(stub_pid, :release)
  end
end
