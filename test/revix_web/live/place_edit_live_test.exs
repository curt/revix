defmodule RevixWeb.PlaceEditLiveTest do
  use RevixWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Revix.PlacesFixtures

  alias Revix.Places

  # ── Authentication & Authorization ──────────────────────────────────────────

  describe "unauthenticated access" do
    test "redirects to sign-in when not authenticated", %{conn: conn} do
      place = place_fixture()
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/places/#{place.id}/edit")
      assert path =~ "/people/signin"
    end
  end

  describe "authorization" do
    setup :register_and_log_in_person

    test "redirects non-owner with flash error", %{conn: conn} do
      place = place_fixture()

      {:error, {:redirect, %{to: path, flash: flash}}} =
        live(conn, ~p"/places/#{place.id}/edit")

      assert path == "/"
      assert flash["error"] == "You do not have permission to access this page."
    end

    test "redirects to /places for nonexistent place", %{conn: conn, person: person} do
      Revix.People.set_person_role(person, :owner)
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/places/11111111111/edit")
      assert path == "/places"
    end
  end

  # ── Mount ────────────────────────────────────────────────────────────────────

  describe "authenticated mount as owner" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)

      place =
        place_fixture(%{
          name: "Test Cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      {:ok, place: place}
    end

    test "renders form pre-populated with place name", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")
      assert html =~ "Test Cafe"
    end

    test "renders form pre-populated with latitude and longitude", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")
      assert html =~ "40.0"
      assert html =~ "-105.0"
    end

    test "renders osm_type select and osm_id input", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")
      assert html =~ "OSM Type"
      assert html =~ "OSM ID"
    end

    test "does not show sync/unlink buttons when no OSM link", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")
      refute html =~ "Sync from OSM"
      refute html =~ "Unlink"
    end

    test "shows sync and unlink buttons when place has OSM link", %{conn: conn} do
      place = place_fixture(%{osm_type: :node, osm_id: 12345})

      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")
      assert html =~ "Sync from OSM"
      assert html =~ "Unlink"
    end

    test "hides search nearby, OSM type, and OSM ID inputs when place has OSM link",
         %{conn: conn} do
      place = place_fixture(%{osm_type: :node, osm_id: 12345})

      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")
      refute html =~ "Search nearby"
      refute html =~ "OSM Type"
      refute html =~ "OSM ID"
    end

    test "renders OSM type pre-populated when place has OSM link", %{conn: conn} do
      place = place_fixture(%{osm_type: :way, osm_id: 99999})

      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")
      assert html =~ "99999"
    end
  end

  # ── Validate ─────────────────────────────────────────────────────────────────

  describe "validate" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      {:ok, place: place}
    end

    test "shows inline error for blank name", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html =
        view
        |> form("#place-edit-form", place: %{name: ""})
        |> render_change()

      assert html =~ "can&#39;t be blank"
    end

    test "shows inline error for out-of-range latitude", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html =
        view
        |> form("#place-edit-form", place: %{name: "Test", latitude: "91.0", longitude: "-105.0"})
        |> render_change()

      assert html =~ "must be less than or equal to"
    end

    test "renders slug field with current place slug", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/edit")

      assert html =~ place.slug
    end

    test "shows inline error for invalid slug format", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html =
        view
        |> form("#place-edit-form", place: %{slug: "Invalid Slug!"})
        |> render_change()

      assert html =~ "use only lowercase letters, digits, and hyphens"
    end

    test "shows inline error for empty slug", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html =
        view
        |> form("#place-edit-form", place: %{slug: ""})
        |> render_change()

      assert html =~ "can&#39;t be blank"
    end
  end

  # ── Save ─────────────────────────────────────────────────────────────────────

  describe "save" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture(%{name: "Original Name"})
      {:ok, place: place}
    end

    test "updates name and redirects to place show", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      {:ok, conn} =
        view
        |> form("#place-edit-form",
          place: %{name: "Updated Name", latitude: "40.0", longitude: "-105.0"}
        )
        |> render_submit()
        |> follow_redirect(conn)

      assert conn.resp_body =~ "Updated Name"
      assert conn.request_path =~ "/places/#{place.id}"
    end

    test "returns validation errors without redirecting", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html =
        view
        |> form("#place-edit-form", place: %{name: "", latitude: "40.0", longitude: "-105.0"})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
    end

    test "saves explicit slug and redirects to url containing the new slug", %{
      conn: conn,
      place: place
    } do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      {:ok, conn} =
        view
        |> form("#place-edit-form",
          place: %{
            name: place.name,
            latitude: "40.0",
            longitude: "-105.0",
            slug: "custom-slug"
          }
        )
        |> render_submit()
        |> follow_redirect(conn)

      assert conn.request_path =~ "custom-slug"
    end

    test "returns error for invalid slug without redirecting", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html =
        view
        |> form("#place-edit-form",
          place: %{
            name: place.name,
            latitude: "40.0",
            longitude: "-105.0",
            slug: "Bad Slug!"
          }
        )
        |> render_submit()

      assert html =~ "use only lowercase letters, digits, and hyphens"
    end

    test "can link a place to OSM by providing type and ID", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      {:ok, _conn} =
        view
        |> form("#place-edit-form",
          place: %{
            name: "OSM Place",
            latitude: "40.0",
            longitude: "-105.0",
            osm_type: "node",
            osm_id: "55555"
          }
        )
        |> render_submit()
        |> follow_redirect(conn)

      {:ok, updated} = Places.get_local_place(place.id)
      assert updated.osm_type == :node
      assert updated.osm_id == 55_555
    end
  end

  # ── Unlink OSM ───────────────────────────────────────────────────────────────

  describe "unlink_osm" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture(%{osm_type: :node, osm_id: 12345})
      {:ok, place: place}
    end

    test "clears osm_type and osm_id from the database", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      render_click(view, "unlink_osm")

      {:ok, updated} = Places.get_local_place(place.id)
      assert updated.osm_type == nil
      assert updated.osm_id == nil
    end

    test "hides sync and unlink buttons after unlinking", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html = render_click(view, "unlink_osm")

      refute html =~ "Sync from OSM"
      refute html =~ "Unlink"
    end

    test "shows search nearby, OSM type, and OSM ID inputs after unlinking",
         %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")

      html = render_click(view, "unlink_osm")

      assert html =~ "Search nearby"
      assert html =~ "OSM Type"
      assert html =~ "OSM ID"
    end
  end

  # ── Unsaved edits ─────────────────────────────────────────────────────────────

  # Unlinking saves without leaving the page, and choosing an OSM result or
  # syncing fills fields without typing, so the server says whether there
  # are unsaved edits; the UnsavedChanges hook trusts data-dirty.
  describe "unsaved edits" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture(%{name: "Corner Spot", osm_type: :node, osm_id: 12345})
      {:ok, place: place}
    end

    defp dirty?(view, value),
      do: has_element?(view, "#place-edit-form[phx-hook=UnsavedChanges][data-dirty=#{value}]")

    test "start clean and follow the fields", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      assert dirty?(view, false)

      view |> form("#place-edit-form", place: %{name: "Renamed"}) |> render_change()
      assert dirty?(view, true)

      view |> form("#place-edit-form", place: %{name: "Corner Spot"}) |> render_change()
      assert dirty?(view, false)
    end

    test "stay after a save fails", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      view |> form("#place-edit-form", place: %{name: ""}) |> render_submit()

      assert dirty?(view, true)
    end

    test "are none after unlinking, which saves", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      render_click(view, "unlink_osm")

      assert dirty?(view, false)
    end

    test "survive unlinking", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      view |> form("#place-edit-form", place: %{name: "Renamed"}) |> render_change()

      render_click(view, "unlink_osm")

      assert has_element?(view, "#place-edit-form input[name='place[name]'][value='Renamed']")
      assert dirty?(view, true)
      assert {:ok, %{name: "Corner Spot", osm_id: nil}} = Places.get_local_place(place.id)
    end

    test "include an OSM result chosen from the search", %{conn: conn} do
      place = place_fixture()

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

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)
      render_click(view, "search_nearby")
      wait_for_text(view, "Big Building")
      assert dirty?(view, false)

      render_click(view, "select_osm_result", %{"index" => "0"})

      assert dirty?(view, true)
    end

    test "ignore a sync that finishes after unlinking", %{conn: conn, place: place} do
      test = self()

      Req.Test.stub(:overpass, fn conn ->
        # The sync makes more than one request; hold only the first.
        if !Process.get(:answered) do
          send(test, {:syncing, self()})

          receive do
            :answer -> Process.put(:answered, true)
          end
        end

        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 12345,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"name" => "Late"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)
      render_click(view, "sync_osm")
      assert_receive {:syncing, stub}
      render_click(view, "unlink_osm")

      ref = Process.monitor(stub)
      send(stub, :answer)
      assert_receive {:DOWN, ^ref, :process, _, _}

      refute render(view) =~ "Late"
      assert dirty?(view, false)
    end

    test "include fields filled by a sync", %{conn: conn, place: place} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 12345,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"name" => "Synced Name"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)
      render_click(view, "sync_osm")
      wait_for_osm_sync(view)

      assert dirty?(view, true)
    end
  end

  # ── Search nearby ─────────────────────────────────────────────────────────────

  describe "search_nearby" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      {:ok, place: place}
    end

    test "shows nearby OSM results after search completes", %{conn: conn, place: place} do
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

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      html = wait_for_text(view, "Nearby Cafe")

      assert html =~ "Nearby Cafe"
      assert html =~ "OSM"
      assert html =~ ~r/— \d+ m</
    end

    @tag :capture_log
    test "shows an OSM error instead of no-results when Overpass fails", %{
      conn: conn,
      place: place
    } do
      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 504, "Gateway Timeout") end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      html = wait_for_text(view, "reach OpenStreetMap")

      assert html =~ "reach OpenStreetMap"
      refute html =~ "No places found nearby"
    end

    @tag :capture_log
    test "clears the OSM error when a later search succeeds", %{conn: conn, place: place} do
      fail? = :atomics.new(1, [])
      :atomics.put(fail?, 1, 1)

      Req.Test.stub(:overpass, fn conn ->
        if :atomics.get(fail?, 1) == 1,
          do: Plug.Conn.send_resp(conn, 504, "Gateway Timeout"),
          else: Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      wait_for_text(view, "reach OpenStreetMap")

      :atomics.put(fail?, 1, 0)
      render_click(view, "search_nearby")
      html = wait_for_text(view, "No places found nearby")

      assert html =~ "No places found nearby"
      refute html =~ "reach OpenStreetMap"
    end

    test "shows 'No places found nearby' when OSM returns empty", %{conn: conn, place: place} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      html = wait_until_text_absent(view, "Searching for nearby places")

      assert html =~ "No places found nearby"
    end

    test "selecting an OSM result pre-fills osm_type and osm_id", %{conn: conn, place: place} do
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

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      wait_for_text(view, "Big Building")

      html = render_click(view, "select_osm_result", %{"index" => "0"})

      assert html =~ "77777"
    end

    test "selecting an OSM result keeps an edited slug and city", %{conn: conn, place: place} do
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

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      view
      |> form("#place-edit-form", place: %{slug: "renamed-spot", country: "us", city: "boulder"})
      |> render_change()

      render_click(view, "search_nearby")
      wait_for_text(view, "Big Building")
      render_click(view, "select_osm_result", %{"index" => "0"})

      assert has_element?(view, "input[name='place[slug]'][value='renamed-spot']")
      assert has_element?(view, "input[name='place[city]'][value='boulder']")
    end

    test "invalid OSM selection index does not crash", %{conn: conn, place: place} do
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

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      wait_for_text(view, "Big Building")

      html = render_click(view, "select_osm_result", %{"index" => "invalid"})

      assert html =~ "Edit Place"
      assert html =~ "Big Building"
    end

    test "toggle_osm_list collapses and expands the result list", %{conn: conn, place: place} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 1,
              "lat" => 40.0,
              "lon" => -105.0,
              "tags" => %{"name" => "Some Place", "amenity" => "cafe"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      wait_for_text(view, "Some Place")

      html_collapsed = render_click(view, "toggle_osm_list")
      refute html_collapsed =~ "Some Place"

      html_expanded = render_click(view, "toggle_osm_list")
      assert html_expanded =~ "Some Place"
    end
  end

  # ── Sync from OSM ─────────────────────────────────────────────────────────────

  describe "sync_osm" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture(%{osm_type: :node, osm_id: 12345})
      {:ok, place: place}
    end

    test "populates name and coordinates from OSM on success", %{conn: conn, place: place} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 12345,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"name" => "Synced Name"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      assert html =~ "Synced Name"
      assert html =~ "51.5"
      assert html =~ "-0.1"
    end

    test "fills the address and blank location fields from OSM", %{conn: conn, person: _} do
      place =
        place_fixture(%{
          osm_type: :node,
          osm_id: 777,
          country: "us",
          city: "gunbarrel",
          street_address: "Old street",
          postal_code: "80301"
        })

      stub_overpass_element(
        %{
          "type" => "node",
          "id" => 777,
          "lat" => 40.0,
          "lon" => -105.25,
          "tags" => %{
            "name" => "Pearl Cafe",
            "addr:housenumber" => "1",
            "addr:street" => "Pearl St",
            "addr:state" => "CO"
          }
        },
        us_boundaries()
      )

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "sync_osm")
      wait_for_osm_sync(view)

      assert has_element?(view, ~s|input[name="place[street_address]"][value="1 Pearl St"]|)
      assert has_element?(view, ~s|input[name="place[region]"][value="CO"]|)
      refute has_element?(view, ~s|input[name="place[postal_code]"][value="80301"]|)
      assert has_element?(view, ~s|input[name="place[city]"][value="gunbarrel"]|)
      assert has_element?(view, ~s|input[name="place[secondary]"][value="co"]|)
    end

    test "keeps the sync button after editing a linked place's form", %{conn: conn} do
      place = place_fixture(%{osm_type: :node, osm_id: 780})

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      view |> form("#place-edit-form", place: %{locality: "Edited Town"}) |> render_change()

      assert has_element?(view, ~s|button[phx-click="sync_osm"]|)
    end

    test "keeps an unsaved address edit OSM does not have", %{conn: conn} do
      place = place_fixture(%{osm_type: :node, osm_id: 779, locality: "Saved Town"})

      stub_overpass_element(%{
        "type" => "node",
        "id" => 779,
        "lat" => 40.0,
        "lon" => -105.25,
        "tags" => %{"name" => "Pearl Cafe"}
      })

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      view |> form("#place-edit-form", place: %{locality: "Edited Town"}) |> render_change()
      render_click(view, "sync_osm")
      wait_for_osm_sync(view)

      assert has_element?(view, ~s|input[name="place[locality]"][value="Edited Town"]|)
    end

    test "saves the synced address", %{conn: conn} do
      place = place_fixture(%{osm_type: :node, osm_id: 778})

      stub_overpass_element(%{
        "type" => "node",
        "id" => 778,
        "lat" => 40.0,
        "lon" => -105.25,
        "tags" => %{"name" => "Pearl Cafe", "addr:postcode" => "80302"}
      })

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)
      render_click(view, "sync_osm")
      wait_for_osm_sync(view)

      view |> form("#place-edit-form") |> render_submit()

      assert Revix.Repo.get!(Revix.Places.Place, place.id).postal_code == "80302"
    end

    test "shows inline error when OSM element not found", %{conn: conn, place: place} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      assert html =~ "OSM element not found"
    end

    @tag :capture_log
    test "shows inline error on HTTP error", %{conn: conn, place: place} do
      Req.Test.stub(:overpass, fn conn ->
        conn
        |> Plug.Conn.put_status(500)
        |> Plug.Conn.send_resp(500, "Server Error")
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      assert html =~ "Failed to fetch from OSM"
    end

    test "clears spinner after sync completes", %{conn: conn, place: place} do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 12345,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"name" => "Done"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      refute html =~ "loading-spinner loading-xs"
    end

    test "sync is available after selecting an OSM result without a prior saved link",
         %{conn: conn} do
      place = place_fixture()

      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 55555,
              "lat" => 40.5,
              "lon" => -105.5,
              "tags" => %{"name" => "New Link"}
            }
          ]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "search_nearby")
      wait_for_text(view, "New Link")

      render_click(view, "select_osm_result", %{"index" => "0"})

      render_click(view, "sync_osm")
      html = wait_for_osm_sync(view)

      assert html =~ "New Link"
      assert html =~ "40.5"
      assert html =~ "-105.5"
    end

    test "shows a synced element", %{conn: conn, place: place} do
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

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/edit")
      Req.Test.allow(:overpass, self(), view.pid)

      render_click(view, "sync_osm")
      html_done = wait_for_osm_sync(view)
      assert html_done =~ "Nearby Cafe"
    end

    test "a crashed search or sync stops loading and logs why" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, osm_loading: true, osm_sync_loading: true}
      }

      log =
        capture_log(fn ->
          assert {:noreply, searched} =
                   RevixWeb.PlaceEditLive.handle_async(:osm_search, {:exit, :boom}, socket)

          refute searched.assigns.osm_loading

          assert {:noreply, synced} =
                   RevixWeb.PlaceEditLive.handle_async(:osm_sync, {:exit, :boom}, socket)

          refute synced.assigns.osm_sync_loading
          assert synced.assigns.osm_sync_error =~ "failed unexpectedly"
        end)

      assert log =~ "task exited: :boom"
    end

    test "ignores a cancelled search or sync" do
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, osm_sync_error: nil}}

      assert {:noreply, ^socket} =
               RevixWeb.PlaceEditLive.handle_async(
                 :osm_sync,
                 {:exit, {:shutdown, :cancel}},
                 socket
               )
    end
  end

  # ── OSM badge on show page ────────────────────────────────────────────────────

  describe "OSM badge on place show page" do
    test "shows OSM badge when place has osm link", %{conn: conn} do
      place = place_fixture(%{osm_type: :node, osm_id: 12345, slug: nil})

      conn = get(conn, ~p"/places/#{place.id}")
      assert conn.resp_body =~ "openstreetmap.org/node/12345"
    end

    test "does not show OSM badge when place has no osm link", %{conn: conn} do
      place = place_fixture(%{slug: nil})

      conn = get(conn, ~p"/places/#{place.id}")
      refute conn.resp_body =~ "openstreetmap.org"
    end
  end
end
