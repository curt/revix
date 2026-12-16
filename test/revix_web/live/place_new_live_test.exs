defmodule RevixWeb.PlaceNewLiveTest do
  use RevixWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures

  # ── Authentication ────────────────────────────────────────────────────────────

  describe "unauthenticated access" do
    test "redirects to sign-in when not authenticated", %{conn: conn} do
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/places/new")
      assert path =~ "/people/signin"
    end
  end

  # ── Authorization ─────────────────────────────────────────────────────────────

  describe "non-owner access" do
    setup :register_and_log_in_person

    test "redirects non-owner with flash error", %{conn: conn} do
      {:error, {:redirect, %{to: path, flash: flash}}} = live(conn, ~p"/places/new")
      assert path == "/"
      assert flash["error"] == "You do not have permission to access this page."
    end
  end

  # ── Mount ─────────────────────────────────────────────────────────────────────

  describe "owner mount" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    test "renders new place form", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/places/new")
      assert html =~ "New Place"
      assert html =~ "Name"
      assert html =~ "Latitude"
      assert html =~ "Longitude"
    end

    test "renders locate button", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/places/new")
      assert html =~ "locate-btn"
      assert html =~ "Locate me"
    end

    test "renders OSM type and OSM ID inputs", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/places/new")
      assert html =~ "OSM Type"
      assert html =~ "OSM ID"
    end

    test "does not show sync button when OSM fields are empty", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/places/new")
      refute html =~ "Sync from OSM"
    end

    test "shows search nearby button", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/places/new")
      assert html =~ "Search nearby"
    end
  end

  # ── Validate ──────────────────────────────────────────────────────────────────

  describe "validate" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    test "shows inline error for blank name", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html =
        view
        |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
        |> render_change()

      assert html =~ "can&#39;t be blank"
    end

    test "shows inline error for out-of-range latitude", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html =
        view
        |> form("#place-new-form", place: %{name: "Test", latitude: "91.0", longitude: "-105.0"})
        |> render_change()

      assert html =~ "must be less than or equal to"
    end

    test "shows inline error for out-of-range longitude", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html =
        view
        |> form("#place-new-form", place: %{name: "Test", latitude: "40.0", longitude: "181.0"})
        |> render_change()

      assert html =~ "must be less than or equal to"
    end

    test "osm_type and osm_id inputs persist through validate", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html =
        view
        |> form("#place-new-form",
          place: %{
            name: "X",
            latitude: "40.0",
            longitude: "-105.0",
            osm_type: "node",
            osm_id: "9999"
          }
        )
        |> render_change()

      assert html =~ "9999"
    end

    test "sync button appears when both osm_type and osm_id are filled", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html =
        view
        |> form("#place-new-form",
          place: %{
            name: "X",
            latitude: "40.0",
            longitude: "-105.0",
            osm_type: "node",
            osm_id: "9999"
          }
        )
        |> render_change()

      assert html =~ "Sync from OSM"
    end
  end

  # ── Locate event ──────────────────────────────────────────────────────────────

  describe "locate event" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    test "pre-fills lat/lon in form when fields are empty", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html = render_hook(view, "locate", %{lat: 51.5, lon: -0.1, accuracy: 20.0})

      assert html =~ "51.5"
      assert html =~ "-0.1"
    end

    test "does not overwrite lat/lon when already set", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      view
      |> form("#place-new-form", place: %{name: "X", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      html = render_hook(view, "locate", %{lat: 51.5, lon: -0.1, accuracy: 20.0})

      assert html =~ "40.0"
      assert html =~ "-105.0"
      refute html =~ "51.5"
    end
  end

  # ── Save ──────────────────────────────────────────────────────────────────────

  describe "save" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    test "flags a city without a country while typing, as saving would", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html =
        view
        |> form("#place-new-form",
          place: %{name: "Somewhere", latitude: "1.0", longitude: "1.0", city: "boulder"}
        )
        |> render_change()

      assert html =~ "requires country to be set"
    end

    test "saves the country and city entered on the form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      view
      |> form("#place-new-form",
        place: %{
          name: "Desert Cafe",
          latitude: "33.5",
          longitude: "-111.9",
          country: "us",
          city: "scottsdale"
        }
      )
      |> render_submit()

      place = Revix.Repo.get_by!(Revix.Places.Place, name: "Desert Cafe")
      assert {place.country, place.city} == {"us", "scottsdale"}
    end

    test "creates place and redirects to place show page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      {:ok, conn} =
        view
        |> form("#place-new-form",
          place: %{name: "New Cafe", latitude: "40.0", longitude: "-105.0"}
        )
        |> render_submit()
        |> follow_redirect(conn)

      assert conn.resp_body =~ "New Cafe"
      assert conn.request_path =~ "/places/"
    end

    test "shows validation errors and stays on page when name is blank", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html =
        view
        |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert html =~ "New Place"
    end

    test "persists osm_type and osm_id on create", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      {:ok, _conn} =
        view
        |> form("#place-new-form",
          place: %{
            name: "OSM Cafe",
            latitude: "40.0",
            longitude: "-105.0",
            osm_type: "node",
            osm_id: "77777"
          }
        )
        |> render_submit()
        |> follow_redirect(conn)

      places = Revix.Repo.all(Revix.Places.Place)
      assert length(places) == 1
      [place] = places
      assert place.name == "OSM Cafe"
      assert place.osm_type == :node
      assert place.osm_id == 77_777
    end
  end

  # ── Sync from OSM ─────────────────────────────────────────────────────────────

  describe "sync_osm" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    test "populates name and coordinates from OSM on success", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 12345,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"name" => "Synced Place"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form",
        place: %{name: "", latitude: "", longitude: "", osm_type: "node", osm_id: "12345"}
      )
      |> render_change()

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      assert html =~ "Synced Place"
      assert html =~ "51.5"
      assert html =~ "-0.1"
    end

    test "shows inline error when OSM element not found", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form",
        place: %{name: "", latitude: "", longitude: "", osm_type: "node", osm_id: "99999"}
      )
      |> render_change()

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      assert html =~ "OSM element not found"
    end

    @tag :capture_log
    test "shows inline error on HTTP failure", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.transport_error(conn, :timeout)
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form",
        place: %{name: "", latitude: "", longitude: "", osm_type: "node", osm_id: "1"}
      )
      |> render_change()

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      assert html =~ "Failed to fetch from OSM"
    end

    test "does nothing when osm_type and osm_id are blank", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html_before = render(view)
      render_click(view, "sync_osm")
      html_after = render(view)

      assert html_before == html_after
    end
  end

  # ── Task DOWN handler ─────────────────────────────────────────────────────────

  describe "sync_osm address and location" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    test "fills the address and location fields from OSM", %{conn: conn} do
      stub_overpass_element(
        %{
          "type" => "node",
          "id" => 12345,
          "lat" => 40.0,
          "lon" => -105.25,
          "tags" => %{"name" => "Pearl Cafe", "addr:street" => "Pearl St"}
        },
        us_boundaries()
      )

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form",
        place: %{name: "", latitude: "", longitude: "", osm_type: "node", osm_id: "12345"}
      )
      |> render_change()

      render_click(view, "sync_osm")
      wait_for_osm_sync(view)

      assert has_element?(view, ~s|input[name="place[street_address]"][value="Pearl St"]|)
      assert has_element?(view, ~s|input[name="place[country]"][value="us"]|)
      assert has_element?(view, ~s|input[name="place[city]"][value="Boulder"]|)
      assert has_element?(view, ~s|input[name="place[secondary]"][value="co"]|)
    end

    test "keeps typed address fields OSM does not have", %{conn: conn} do
      stub_overpass_element(%{
        "type" => "node",
        "id" => 12345,
        "lat" => 40.0,
        "lon" => -105.25,
        "tags" => %{"name" => "Pearl Cafe"}
      })

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form",
        place: %{name: "", osm_type: "node", osm_id: "12345", locality: "Typed Town"}
      )
      |> render_change()

      render_click(view, "sync_osm")
      wait_for_osm_sync(view)

      assert has_element?(view, ~s|input[name="place[locality]"][value="Typed Town"]|)
    end
  end

  describe "task DOWN handler" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    @tag :capture_log
    test "clears osm_sync_loading and shows error on unexpected task crash", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.transport_error(conn, :timeout)
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form",
        place: %{name: "", latitude: "", longitude: "", osm_type: "node", osm_id: "1"}
      )
      |> render_change()

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      refute html =~ "loading-spinner loading-xs"
    end

    test "lists nearby OSM results with their distance", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 9000,
              "lat" => 40.001,
              "lon" => -105.001,
              "tags" => %{"name" => "Nearby Cafe", "amenity" => "cafe"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")

      html_done = wait_for_text(view, "Nearby Cafe")
      assert html_done =~ "Nearby Cafe"
      assert html_done =~ ~r/— \d+ m</
    end

    test "a crashed search or sync stops loading and logs why" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, osm_loading: true, osm_sync_loading: true}
      }

      log =
        capture_log(fn ->
          assert {:noreply, searched} =
                   RevixWeb.PlaceNewLive.handle_async(:osm_search, {:exit, :boom}, socket)

          refute searched.assigns.osm_loading

          assert {:noreply, synced} =
                   RevixWeb.PlaceNewLive.handle_async(:osm_sync, {:exit, :boom}, socket)

          refute synced.assigns.osm_sync_loading
          assert synced.assigns.osm_sync_error =~ "failed unexpectedly"
        end)

      assert log =~ "task exited: :boom"
    end

    test "ignores a cancelled search or sync" do
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, osm_sync_error: nil}}

      assert {:noreply, ^socket} =
               RevixWeb.PlaceNewLive.handle_async(
                 :osm_sync,
                 {:exit, {:shutdown, :cancel}},
                 socket
               )
    end
  end

  # ── Search nearby ─────────────────────────────────────────────────────────────

  describe "search_nearby" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      :ok
    end

    test "search nearby button is visible on mount", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/places/new")
      assert html =~ "Search nearby"
    end

    test "shows nearby OSM results after search completes", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 9000,
              "lat" => 40.001,
              "lon" => -105.001,
              "tags" => %{"name" => "Nearby Cafe", "amenity" => "cafe"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")
      html = wait_for_text(view, "Nearby Cafe")

      assert html =~ "Nearby Cafe"
      assert html =~ "OSM"
    end

    @tag :capture_log
    test "shows an OSM error instead of no-results when Overpass fails", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 504, "Gateway Timeout") end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")
      html = wait_for_text(view, "reach OpenStreetMap")

      assert html =~ "reach OpenStreetMap"
      refute html =~ "No places found nearby"
    end

    @tag :capture_log
    test "clears the OSM error when a later search succeeds", %{conn: conn} do
      fail? = :atomics.new(1, [])
      :atomics.put(fail?, 1, 1)

      Req.Test.stub(:overpass, fn conn ->
        if :atomics.get(fail?, 1) == 1,
          do: Plug.Conn.send_resp(conn, 504, "Gateway Timeout"),
          else: Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")
      wait_for_text(view, "reach OpenStreetMap")

      :atomics.put(fail?, 1, 0)
      render_click(view, "search_nearby")
      html = wait_for_text(view, "No places found nearby")

      assert html =~ "No places found nearby"
      refute html =~ "reach OpenStreetMap"
    end

    test "shows 'No places found nearby' when OSM returns empty", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")
      html = wait_until_text_absent(view, "Searching for nearby places")

      assert html =~ "No places found nearby"
    end

    test "selecting an OSM result pre-fills osm_type and osm_id", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "way",
              "id" => 77777,
              "center" => %{"lat" => 40.001, "lon" => -105.001},
              "tags" => %{"name" => "Big Building", "tourism" => "museum"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")
      wait_for_text(view, "Big Building")

      html = render_click(view, "select_osm_result", %{"index" => "0"})

      assert html =~ "77777"
    end

    test "selecting an OSM result keeps the country and city typed so far", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "way",
              "id" => 77777,
              "center" => %{"lat" => 40.001, "lon" => -105.001},
              "tags" => %{"name" => "Big Building", "tourism" => "museum"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form",
        place: %{name: "", latitude: "40.0", longitude: "-105.0", country: "us", city: "boulder"}
      )
      |> render_change()

      render_click(view, "search_nearby")
      wait_for_text(view, "Big Building")
      render_click(view, "select_osm_result", %{"index" => "0"})

      assert has_element?(view, "input[name='place[city]'][value='boulder']")
    end

    test "invalid OSM selection index does not crash", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "way",
              "id" => 77777,
              "center" => %{"lat" => 40.001, "lon" => -105.001},
              "tags" => %{"name" => "Big Building", "tourism" => "museum"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")
      wait_for_text(view, "Big Building")

      html = render_click(view, "select_osm_result", %{"index" => "invalid"})

      assert html =~ "New Place"
      assert html =~ "Big Building"
    end

    test "toggle_osm_list collapses and expands the result list", %{conn: conn} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 1,
              "lat" => 40.0,
              "lon" => -105.0,
              "tags" => %{"name" => "Togglable Place"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/new")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-new-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
      |> render_change()

      render_click(view, "search_nearby")
      wait_for_text(view, "Togglable Place")

      html = render_click(view, "toggle_osm_list")
      refute html =~ "Togglable Place"

      html = render_click(view, "toggle_osm_list")
      assert html =~ "Togglable Place"
    end

    test "search nearby does nothing when lat/lon are blank", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/places/new")

      html_before = render(view)
      render_click(view, "search_nearby")
      html_after = render(view)

      assert html_before == html_after
    end
  end

  # ── Nav menu item ─────────────────────────────────────────────────────────────

  describe "nav menu item" do
    test "shows New Place link for owner", %{conn: conn} do
      person = person_fixture()
      Revix.People.set_person_role(person, :owner)
      conn = log_in_person(conn, person)

      {:ok, _view, html} = live(conn, ~p"/places/new")
      assert html =~ "New Place"
      assert html =~ ~s(/places/new)
    end

    test "does not show New Place link for non-owner", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      conn = get(conn, ~p"/places")
      refute conn.resp_body =~ ~s(href="/places/new")
    end
  end
end
