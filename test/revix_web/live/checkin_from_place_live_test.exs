defmodule RevixWeb.CheckinFromPlaceLiveTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.PlacesFixtures
  import Revix.PeopleFixtures

  alias Revix.Entries

  # ── Authentication & Authorization ──────────────────────────────────────────

  describe "unauthenticated access" do
    test "redirects to sign in when not authenticated", %{conn: conn} do
      place = place_fixture()
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/places/#{place.id}/checkins/new")
      assert path =~ "/people/signin"
    end
  end

  describe "authorization" do
    setup :register_and_log_in_person

    test "a signed-in person who isn't the owner can check in from a place", %{
      conn: conn,
      person: person
    } do
      place = place_fixture()
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      local =
        NaiveDateTime.utc_now(:second)
        |> NaiveDateTime.add(-5, :minute)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      view
      |> form("#checkin-form", checkin: %{starts_at_local: local, starts_tz: "Etc/UTC"})
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: path}}} = render_click(view, "confirm_publish", %{})

      assert path =~ "/checkins/"
      assert [%{place_uri: place_uri}] = Revix.Entries.get_recent_checkins_for_person(person)
      assert place_uri == place.uri
    end

    test "redirects to /places for nonexistent place", %{conn: conn, person: person} do
      Revix.People.set_person_role(person, :owner)
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/places/11111111111/checkins/new")
      assert path == "/places"
    end
  end

  # ── Mount ────────────────────────────────────────────────────────────────────

  describe "authenticated mount as owner" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture(%{slug: "test-cafe"})
      {:ok, place: place}
    end

    test "renders place name in header", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      assert html =~ place.name
    end

    test "does not render place search UI", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      refute html =~ "locate-btn"
      refute html =~ "Locate me"
      refute html =~ "Nearby Places"
      refute html =~ "Place Name"
    end

    test "renders checkin details form", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      assert html =~ "Date and Time"
      assert html =~ "Time Zone"
      assert html =~ "Content"
    end

    test "renders companions and photos sections", %{conn: conn, place: place} do
      {:ok, _view, html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      assert html =~ "Companions"
      assert html =~ "Photos"
    end
  end

  # ── Checkin creation ─────────────────────────────────────────────────────────

  describe "create checkin from place" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      {:ok, place: place}
    end

    test "owner can create a checkin and is redirected to show", %{
      conn: conn,
      place: place,
      person: person
    } do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      future = NaiveDateTime.add(NaiveDateTime.utc_now(:second), 3600, :second)

      local =
        future
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      view
      |> form("#checkin-form", checkin: %{starts_at_local: local, starts_tz: "Etc/UTC"})
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: path}}} = render_click(view, "confirm_publish", %{})

      assert path =~ "/checkins/"

      checkins = Entries.get_local_checkins_for_place(place)
      assert length(checkins) == 1
      assert hd(checkins).author_uri == person.uri
      assert hd(checkins).place_uri == place.uri
    end

    test "validation errors are shown without creating a checkin", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      html =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: "", starts_tz: "Etc/UTC"})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert Entries.get_local_checkins_for_place(place) == []
    end

    test "owner: future datetime is accepted", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      future =
        NaiveDateTime.add(NaiveDateTime.utc_now(:second), 3600, :second)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      view
      |> form("#checkin-form", checkin: %{starts_at_local: future, starts_tz: "Etc/UTC"})
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, _}} = render_click(view, "confirm_publish", %{})

      assert length(Entries.get_local_checkins_for_place(place)) == 1
    end

    test "owner: ancient datetime is accepted", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      view
      |> form("#checkin-form",
        checkin: %{starts_at_local: "2020-01-01T12:00", starts_tz: "Etc/UTC"}
      )
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, _}} = render_click(view, "confirm_publish", %{})

      assert length(Entries.get_local_checkins_for_place(place)) == 1
    end
  end

  # ── Companion management ─────────────────────────────────────────────────────

  describe "companion management" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      {:ok, place: place}
    end

    test "search_companions returns matching suggestions", %{conn: conn, place: place} do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "UrsulaFrom"})

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      html = render_change(view, "search_companions", %{companion_query: "UrsulaFrom"})
      assert html =~ other.display_name
    end

    test "add_companion shows chip in UI", %{conn: conn, place: place} do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "VeraFrom"})

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_change(view, "search_companions", %{companion_query: "VeraFrom"})
      render_click(view, "add_companion", %{"uri" => other.uri})
      assert render(view) =~ other.display_name
    end

    test "remove_companion removes chip from UI", %{conn: conn, place: place} do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "WendyFrom"})

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_change(view, "search_companions", %{companion_query: "WendyFrom"})
      render_click(view, "add_companion", %{"uri" => other.uri})
      assert render(view) =~ other.display_name

      render_click(view, "remove_companion", %{"uri" => other.uri})
      refute render(view) =~ other.display_name
    end

    test "companions are persisted when checkin is created", %{
      conn: conn,
      place: place,
      person: person
    } do
      other = person_fixture()

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_click(view, "add_companion", %{"uri" => other.uri})

      future =
        NaiveDateTime.add(NaiveDateTime.utc_now(:second), 3600, :second)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      view
      |> form("#checkin-form", checkin: %{starts_at_local: future, starts_tz: "Etc/UTC"})
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, _}} = render_click(view, "confirm_publish", %{})

      [checkin] = Entries.get_local_checkins_for_place(place)
      assert Revix.EntryPeople.companion_of?(other.uri, checkin.uri)
      _ = person
    end

    test "saves the chosen tags", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_click(view, "create_tag", %{"name" => "hiking"})

      view
      |> form("#checkin-form",
        checkin: %{starts_at_local: "2026-02-14T14:30", starts_tz: "Etc/UTC"}
      )
      |> render_submit(%{action: "publish"})

      render_click(view, "confirm_publish", %{})

      [checkin] = Entries.get_local_checkins_for_place(place)
      assert [%{name: "hiking"}] = Revix.Tags.list_tags_for_entry(checkin)
    end

    test "a published check-in is announced once its companions are saved",
         %{conn: conn, place: place, person: person} do
      other = person_fixture()
      test_pid = self()
      handler = "companion-saved-#{System.unique_integer([:positive])}"

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_click(view, "add_companion", %{"uri" => other.uri})

      view
      |> form("#checkin-form",
        checkin: %{starts_at_local: "2026-02-14T14:30", starts_tz: "Etc/UTC"}
      )
      |> render_submit(%{action: "publish"})

      # The view's process sends both messages, so they arrive in order.
      :telemetry.attach(
        handler,
        [:revix, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == view.pid and query =~ ~s(INSERT INTO "entry_people"),
            do: send(test_pid, :companion_saved)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")
      render_click(view, "confirm_publish", %{})

      {:messages, messages} = Process.info(self(), :messages)
      author_uri = person.uri

      assert [:companion_saved, :announced] =
               Enum.flat_map(messages, fn
                 :companion_saved -> [:companion_saved]
                 {:checkin_created, %{author_uri: ^author_uri}} -> [:announced]
                 _other -> []
               end)
    end
  end

  # ── set_defaults, validate, caption, alt, reorder ───────────────────────────

  describe "set_defaults and validate" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      {:ok, place: place}
    end

    test "set_defaults updates the form with datetime and timezone", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      render_click(view, "set_defaults", %{
        "local_datetime" => "2025-06-01T12:00",
        "timezone" => "America/Denver"
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.checkin_form.params["starts_tz"] == "America/Denver"
    end

    test "validate event re-renders form", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      html = render_change(view, "validate", %{"checkin" => %{"content" => "Drafting"}})
      assert html =~ "Drafting"
    end

    test "update_caption stores caption for upload ref", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      render_change(view, "update_caption", %{
        "_target" => ["photo_caption", "ref1"],
        "photo_caption" => %{"ref1" => "Nice photo"}
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert get_in(assigns, [:upload_captions, "ref1", :caption]) == "Nice photo"
    end

    test "update_alt stores alt text for upload ref", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      render_change(view, "update_alt", %{
        "_target" => ["photo_alt", "ref1"],
        "photo_alt" => %{"ref1" => "A description"}
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert get_in(assigns, [:upload_captions, "ref1", :alt]) == "A description"
    end

    test "reorder_images updates upload_order", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      render_click(view, "reorder_images", %{
        "order" => [%{"ref" => "ref1", "image_id" => nil}]
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.upload_order == ["ref1"]
    end
  end

  describe "add_companion edge cases" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      {:ok, place: place, person: person}
    end

    test "does not add self as companion", %{conn: conn, place: place, person: person} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_click(view, "add_companion", %{"uri" => person.uri})

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.companions == []
    end

    test "does not add duplicate companion", %{conn: conn, place: place} do
      other = person_fixture()

      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_click(view, "add_companion", %{"uri" => other.uri})
      render_click(view, "add_companion", %{"uri" => other.uri})

      assigns = :sys.get_state(view.pid).socket.assigns
      assert length(assigns.companions) == 1
    end
  end

  # ── File upload ──────────────────────────────────────────────────────────────

  describe "file upload" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      {:ok, place: place}
    end

    test "cancel_upload removes pending upload entry", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      upload =
        file_input(view, "#checkin-form", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "new_photo.jpg",
            content: :binary.copy(<<0>>, 100),
            size: 100,
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "new_photo.jpg")
      assert render(view) =~ "new_photo.jpg"

      [%{"ref" => ref}] = upload.entries
      render_click(view, "cancel_upload", %{"ref" => ref})
      refute render(view) =~ "new_photo.jpg"
    end
  end

  # ── View button ──────────────────────────────────────────────────────────────

  describe "view button" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :owner)
      local = NaiveDateTime.utc_now(:second) |> NaiveDateTime.to_iso8601() |> String.slice(0, 16)
      {:ok, place: place_fixture(), local: local}
    end

    test "shows a View submit button", %{conn: conn, place: place} do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      assert has_element?(view, ~s(#checkin-form button[name="action"][value="view"]))
    end

    test "View creates a draft and redirects to its show page", %{
      conn: conn,
      place: place,
      local: local,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      {:error, {:redirect, %{to: path}}} =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: local, starts_tz: "Etc/UTC"})
        |> render_submit(%{action: "view"})

      [entry] = Revix.Repo.all(Revix.Entries.Entry)
      {:ok, checkin} = Entries.get_local_checkin(entry.id, scope)
      assert is_nil(checkin.published_at_utc)
      assert path == RevixWeb.CanonicalRoutes.checkin_path(checkin.id)
      assert {^path, %{"info" => "Draft saved."}} = assert_redirect(view)
    end

    test "Save as Draft still redirects to the edit page", %{
      conn: conn,
      place: place,
      local: local
    } do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      {:error, {:redirect, %{to: path}}} =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: local, starts_tz: "Etc/UTC"})
        |> render_submit(%{action: "draft"})

      [entry] = Revix.Repo.all(Revix.Entries.Entry)
      assert path == ~p"/checkins/#{entry.id}/edit"
    end

    test "View with invalid params shows errors and creates nothing", %{
      conn: conn,
      place: place
    } do
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")

      html =
        view
        |> form("#checkin-form", checkin: %{starts_at_local: "", starts_tz: "Etc/UTC"})
        |> render_submit(%{action: "view"})

      assert html =~ "can&#39;t be blank"
      assert Revix.Repo.all(Revix.Entries.Entry) == []
    end
  end
end
