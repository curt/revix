defmodule RevixWeb.CheckinEditLiveTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.MediaFixtures

  alias Revix.Entries
  alias Revix.EntryPeople

  # ── Authentication & Authorization ──────────────────────────────────────────

  describe "unauthenticated access" do
    test "redirects to sign in when not authenticated", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert path =~ "/people/signin"
    end
  end

  describe "authorization" do
    setup :register_and_log_in_person

    test "redirects non-author with flash error", %{conn: conn} do
      place = place_fixture()
      other_person = person_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: other_person.uri})

      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert path =~ "/checkins"
    end

    test "returns not-found redirect for nonexistent checkin", %{conn: conn} do
      # Use a valid-format Base58 ID that doesn't exist in the DB
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/checkins/11111111111/edit")
      assert path =~ "/checkins"
    end

    test "redirects author away from a tombstoned checkin with flash error", %{
      conn: conn,
      person: person
    } do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, _} = Entries.tombstone_entry(checkin)

      {:error, {:redirect, %{to: path, flash: flash}}} =
        live(conn, ~p"/checkins/#{checkin.id}/edit")

      assert path =~ "/checkins"
      assert flash["error"] == "This check-in has been deleted."
    end
  end

  # ── Mount ───────────────────────────────────────────────────────────────────

  describe "authenticated mount as author" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: person.uri,
          content: "Original content"
        })

      {:ok, place: place, checkin: checkin}
    end

    test "renders edit form with place name and content", %{
      conn: conn,
      checkin: checkin,
      place: place
    } do
      {:ok, _view, html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert html =~ "Edit Check-in"
      assert html =~ place.name
      assert html =~ "Original content"
    end

    test "edit page does not show place creation UI", %{conn: conn, checkin: checkin} do
      {:ok, _view, html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      refute html =~ "locate-btn"
      refute html =~ "Place Name"
    end
  end

  # ── Content update ───────────────────────────────────────────────────────────

  describe "update checkin content" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, checkin: checkin}
    end

    test "updates content and redirects to show", %{conn: conn, checkin: checkin} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      {:error, {:redirect, %{to: _path}}} =
        view
        |> form("#edit-checkin-form", checkin: %{content: "Updated content"})
        |> render_submit()

      {:ok, updated} = Entries.get_local_checkin(checkin.id)
      assert updated.content == "Updated content"
    end
  end

  describe "visibility on edit page" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, checkin: checkin, place: place}
    end

    test "shows a published checkin's visibility as a badge, not a toggle", %{
      conn: conn,
      person: person,
      place: place
    } do
      checkin =
        checkin_fixture(%{place_uri: place.uri, author_uri: person.uri, visibility: :instance})

      {:ok, view, html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      refute html =~ ~s(name="checkin[visibility]")
      assert has_element?(view, "span.badge", "Instance")
    end

    test "saving keeps a published checkin's visibility", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      {:error, {:redirect, %{to: _path}}} =
        render_submit(view, "submit", %{
          "checkin" => %{"content" => "Updated", "visibility" => "followers"}
        })

      {:ok, updated} =
        Entries.get_local_checkin(checkin.id, Revix.People.Scope.for_person(person))

      assert updated.visibility == :public
    end

    test "a draft checkin shows the toggle and saving changes its visibility", %{
      conn: conn,
      person: person,
      place: place
    } do
      draft =
        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: person.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      {:ok, view, html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      assert html =~ ~s(data-visibility-option="public" aria-pressed="true")

      {:error, {:redirect, _}} =
        render_submit(view, "submit", %{
          "checkin" => %{"content" => "Draft", "visibility" => "followers"},
          "action" => "draft"
        })

      {:ok, updated} =
        Entries.get_local_checkin(draft.id, Revix.People.Scope.for_person(person))

      assert updated.visibility == :followers
    end
  end

  # ── Companion management (immediate) ─────────────────────────────────────────

  describe "companion management on edit page" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, checkin: checkin}
    end

    test "search_companions returns matching suggestions", %{conn: conn, checkin: checkin} do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "FrankEdit"})

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      html = render_change(view, "search_companions", %{companion_query: "FrankEdit"})

      assert html =~ other.display_name
    end

    test "add_companion immediately creates EntryPerson record", %{
      conn: conn,
      checkin: checkin,
      person: person
    } do
      other = person_fixture()

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "add_companion", %{"uri" => other.uri})

      assert EntryPeople.companion_of?(other.uri, checkin.uri)
      _ = person
    end

    test "add_companion shows chip in UI", %{conn: conn, checkin: checkin} do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "HenryChip"})

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "add_companion", %{"uri" => other.uri})

      html = render(view)
      assert html =~ other.display_name
    end

    test "adding yourself is refused and leaves the companions unchanged", %{
      conn: conn,
      checkin: checkin,
      person: person
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "add_companion", %{"uri" => person.uri})

      refute EntryPeople.companion_of?(person.uri, checkin.uri)
      refute has_element?(view, "button[phx-click=remove_companion]")
    end

    test "removing someone who isn't a companion leaves the others", %{
      conn: conn,
      checkin: checkin
    } do
      kept = person_fixture()
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "add_companion", %{"uri" => kept.uri})

      render_click(view, "remove_companion", %{"uri" => person_fixture().uri})

      assert EntryPeople.companion_of?(kept.uri, checkin.uri)
      assert has_element?(view, "button[phx-click=remove_companion][phx-value-uri='#{kept.uri}']")
    end

    test "says companion changes save right away", %{conn: conn, checkin: checkin} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert has_element?(view, "[data-saves-immediately]", "Companion changes save right away")
    end

    test "adding a companion closes the search results", %{conn: conn, checkin: checkin} do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "Quentin"})

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_change(view, "search_companions", %{"companion_query" => "Quentin"})
      assert has_element?(view, "button[data-companion-result]")

      render_click(view, "add_companion", %{"uri" => other.uri})

      refute has_element?(view, "button[data-companion-result]")
    end

    test "remove_companion immediately deletes EntryPerson record", %{
      conn: conn,
      checkin: checkin,
      person: person,
      scope: scope
    } do
      other = person_fixture()
      EntryPeople.add_companion(scope, checkin.uri, other.uri)

      assert EntryPeople.companion_of?(other.uri, checkin.uri)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "remove_companion", %{"uri" => other.uri})

      refute EntryPeople.companion_of?(other.uri, checkin.uri)
      _ = person
    end

    test "remove_companion removes chip from UI", %{
      conn: conn,
      checkin: checkin,
      scope: scope
    } do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "JackChip"})
      EntryPeople.add_companion(scope, checkin.uri, other.uri)

      {:ok, view, html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert html =~ other.display_name

      render_click(view, "remove_companion", %{"uri" => other.uri})
      html = render(view)
      refute html =~ other.display_name
    end

    test "companions loaded from DB are shown on mount", %{
      conn: conn,
      checkin: checkin,
      scope: scope
    } do
      other = person_fixture()
      {:ok, other} = Revix.People.update_person_display_name(other, %{display_name: "KateMount"})
      EntryPeople.add_companion(scope, checkin.uri, other.uri)

      {:ok, _view, html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert html =~ other.display_name
    end
  end

  # ── Image removal ────────────────────────────────────────────────────────────

  describe "image removal" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, checkin: checkin}
    end

    test "request_remove_image opens the confirmation modal", %{
      conn: conn,
      checkin: checkin
    } do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_click(view, "request_remove_image", %{"image-id" => image.id})
      html = render(view)
      # Modal should be rendered (dialog element present)
      assert html =~ ~s(<dialog)
      assert html =~ "Remove photo?"
    end

    test "cancel_remove_image closes the modal without deleting", %{
      conn: conn,
      checkin: checkin
    } do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "request_remove_image", %{"image-id" => image.id})
      render_click(view, "cancel_remove_image", %{})

      html = render(view)
      # Modal should be gone (dialog element not rendered)
      refute html =~ ~s(<dialog)
      # Image should still be attached
      assert Revix.Media.get_images_for_entry(checkin.id) != []
    end

    test "each photo's thumbnail declares the :thumb transform's size", %{
      conn: conn,
      checkin: checkin
    } do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)
      size = Revix.Uploaders.Image.thumb_size()

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      assert has_element?(
               view,
               "[data-image-id='#{image.id}'] img[width='#{size}'][height='#{size}']"
             )
    end

    test "a saved photo offers its inline link to copy; a pending upload doesn't", %{
      conn: conn,
      checkin: checkin
    } do
      image = image_fixture(%{caption: "Sunset"})
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      assert has_element?(
               view,
               "[data-image-id='#{image.id}'] button[type=button][data-copy-text='![Sunset](attachment:#{image.id})']",
               "Copy inline link"
             )

      upload =
        file_input(view, "#edit-checkin-form", :images, [
          %{name: "one.jpg", content: :binary.copy(<<0>>, 100), size: 100, type: "image/jpeg"}
        ])

      render_upload(upload, "one.jpg")
      [ref] = Enum.map(upload.entries, & &1["ref"])

      refute has_element?(view, "#upload-entry-#{ref} [data-copy-text]")
      assert has_element?(view, "#upload-entry-#{ref}", "Save to get an inline link")
    end

    test "photo copy text is translated", %{conn: conn, checkin: checkin} do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, "/fr/checkins/#{checkin.id}/edit")
      assert has_element?(view, "[data-image-id='#{image.id}'] button", "Copier le lien intégré")

      upload =
        file_input(view, "#edit-checkin-form", :images, [
          %{name: "one.jpg", content: :binary.copy(<<0>>, 100), size: 100, type: "image/jpeg"}
        ])

      render_upload(upload, "one.jpg")
      [ref] = Enum.map(upload.entries, & &1["ref"])

      assert has_element?(
               view,
               "#upload-entry-#{ref}",
               "Enregistrez pour obtenir un lien intégré."
             )
    end

    test "each photo has keyboard Move earlier / Move later buttons", %{
      conn: conn,
      checkin: checkin
    } do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      card = "[data-image-id='#{image.id}']"

      assert has_element?(
               view,
               "#{card} button[type=button][data-photo-move=earlier]",
               "Move earlier"
             )

      assert has_element?(
               view,
               "#{card} button[type=button][data-photo-move=later]",
               "Move later"
             )
    end

    test "photos are drawn in the chosen order after a reorder", %{
      conn: conn,
      checkin: checkin
    } do
      [first, second] = [image_fixture(), image_fixture()]
      Revix.Media.attach_image_to_entry(checkin.id, first.id, 0)
      Revix.Media.attach_image_to_entry(checkin.id, second.id, 1)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_hook(view, "reorder_images", %{
        "order" => [%{"image_id" => second.id}, %{"image_id" => first.id}]
      })

      ids =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[data-image-id]")
        |> LazyHTML.attribute("data-image-id")

      assert ids == [second.id, first.id]
    end

    test "confirm_remove_image deletes the image and removes it from UI", %{
      conn: conn,
      checkin: checkin
    } do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "request_remove_image", %{"image-id" => image.id})
      render_click(view, "confirm_remove_image", %{})

      html = render(view)
      # Modal should be gone (dialog element not rendered after confirm)
      refute html =~ ~s(<dialog)
      # Image card should be gone from DOM
      refute html =~ ~s(data-image-id="#{image.id}")
      # Image should no longer be attached
      assert Revix.Media.get_images_for_entry(checkin.id) == []
    end

    test "confirm_remove_image enqueues an Update activity", %{conn: conn, checkin: checkin} do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "request_remove_image", %{"image-id" => image.id})
      render_click(view, "confirm_remove_image", %{})

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Update"}
      )
    end
  end

  # ── File upload on edit ──────────────────────────────────────────────────────

  describe "file upload on edit page" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, checkin: checkin}
    end

    test "pending uploads are drawn in the chosen order after a reorder", %{
      conn: conn,
      checkin: checkin
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      upload =
        file_input(view, "#edit-checkin-form", :images, [
          %{name: "one.jpg", content: :binary.copy(<<0>>, 100), size: 100, type: "image/jpeg"},
          %{name: "two.jpg", content: :binary.copy(<<0>>, 100), size: 100, type: "image/jpeg"}
        ])

      render_upload(upload, "one.jpg")
      render_upload(upload, "two.jpg")
      [first, second] = Enum.map(upload.entries, & &1["ref"])

      render_hook(view, "reorder_images", %{"order" => [%{"ref" => second}, %{"ref" => first}]})

      refs =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[data-ref]")
        |> LazyHTML.attribute("data-ref")

      assert refs == [second, first]
    end

    test "cancel_upload removes pending upload entry", %{conn: conn, checkin: checkin} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      upload =
        file_input(view, "#edit-checkin-form", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "new_photo.jpg",
            content: :binary.copy(<<0>>, 100),
            size: 100,
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "new_photo.jpg")
      html = render(view)
      assert html =~ "new_photo.jpg"

      # Extract the ref from the upload struct and cancel
      [%{"ref" => ref}] = upload.entries
      render_click(view, "cancel_upload", %{"ref" => ref})
      html = render(view)
      refute html =~ "new_photo.jpg"
    end
  end

  # ── Caption, alt, reorder, validate ─────────────────────────────────────────

  describe "caption and alt text updates" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)
      {:ok, checkin: checkin, image: image}
    end

    test "update_caption stores caption for existing image", %{
      conn: conn,
      checkin: checkin,
      image: image
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "update_caption", %{
        "_target" => ["photo_caption", image.id],
        "photo_caption" => %{image.id => "My caption"}
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert get_in(assigns, [:image_captions, image.id, :caption]) == "My caption"
    end

    test "update_alt stores alt text for existing image", %{
      conn: conn,
      checkin: checkin,
      image: image
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "update_alt", %{
        "_target" => ["photo_alt", image.id],
        "photo_alt" => %{image.id => "Alt text"}
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert get_in(assigns, [:image_captions, image.id, :alt]) == "Alt text"
    end

    test "reorder_images updates upload_order and existing_image_order", %{
      conn: conn,
      checkin: checkin,
      image: image
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_click(view, "reorder_images", %{
        "order" => [%{"ref" => "ref1", "image_id" => image.id}]
      })

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.upload_order == ["ref1"]
      assert assigns.existing_image_order == [image.id]
    end
  end

  describe "form validation" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, checkin: checkin}
    end

    test "validate event updates the form changeset", %{conn: conn, checkin: checkin} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      html = render_change(view, "validate", %{"checkin" => %{"content" => "In progress"}})
      assert html =~ "In progress"
    end
  end

  # ── Datetime editing (owner only) ─────────────────────────────────────────────

  describe "datetime editing on edit page" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, place: place, checkin: checkin}
    end

    test "non-owner does not see datetime fields on edit page", %{conn: conn, checkin: checkin} do
      {:ok, _view, html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      refute html =~ ~s(name="checkin[starts_at_local]")
      refute html =~ ~s(name="checkin[starts_tz]")
    end

    test "owner sees datetime fields on edit page", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      Revix.People.set_person_role(person, :owner)
      {:ok, _view, html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert html =~ ~s(name="checkin[starts_at_local]")
      assert html =~ ~s(name="checkin[starts_tz]")
    end

    test "owner can update the checkin datetime", %{conn: conn, person: person, checkin: checkin} do
      Revix.People.set_person_role(person, :owner)
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      new_local =
        NaiveDateTime.utc_now(:second)
        |> NaiveDateTime.add(-2, :hour)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      {:error, {:redirect, %{to: _path}}} =
        view
        |> form("#edit-checkin-form",
          checkin: %{starts_at_local: new_local, starts_tz: "Etc/UTC"}
        )
        |> render_submit()

      {:ok, updated} = Revix.Entries.get_local_checkin(checkin.id)
      assert updated.starts_tz == "Etc/UTC"
    end

    test "non-owner submit ignores datetime params even if injected", %{
      conn: conn,
      checkin: checkin
    } do
      original_utc = checkin.starts_at_utc

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      future =
        NaiveDateTime.utc_now(:second)
        |> NaiveDateTime.add(3600, :second)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      # Inject datetime params directly — the update changeset ignores them for non-owners
      {:error, {:redirect, _}} =
        render_submit(view, "submit", %{
          "checkin" => %{
            "content" => "Updated",
            "starts_at_local" => future,
            "starts_tz" => "Etc/UTC"
          }
        })

      {:ok, updated} = Revix.Entries.get_local_checkin(checkin.id)
      assert updated.starts_at_utc == original_utc
    end
  end

  # ── Draft checkin publish flow ────────────────────────────────────────────────

  describe "draft checkin — publish flow" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()

      draft =
        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: person.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      {:ok, place: place, draft: draft}
    end

    test "shows Save as Draft and Publish buttons for draft checkin", %{conn: conn, draft: draft} do
      {:ok, _view, html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      assert html =~ "Save as Draft"
      assert html =~ "Publish"
      refute html =~ "Save Changes"
    end

    test "Publish button shows confirmation modal", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")

      view
      |> form("#edit-checkin-form", checkin: %{content: "Ready to publish"})
      |> render_submit(%{action: "publish"})

      html = render(view)
      assert html =~ "Publish this check-in?"
      assert html =~ "You can edit or delete it later, but you can"
      refute html =~ "cannot be undone"
    end

    test "confirm_publish sets published_at and redirects", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")

      view
      |> form("#edit-checkin-form", checkin: %{content: "Published!"})
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_publish", %{})

      {:ok, updated} = Entries.get_local_checkin(draft.id)
      assert updated.published_at_utc != nil
    end

    test "cancel_publish hides modal", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")

      view
      |> form("#edit-checkin-form", checkin: %{content: "Maybe later"})
      |> render_submit(%{action: "publish"})

      render_click(view, "cancel_publish", %{})
      html = render(view)
      refute html =~ "Publish this check-in?"
    end
  end

  # ── Delete checkin flow ──────────────────────────────────────────────────────

  describe "delete checkin — draft only" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()

      draft =
        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: person.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      published = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})

      {:ok, place: place, draft: draft, published: published}
    end

    test "shows Delete button for draft checkin", %{conn: conn, draft: draft} do
      {:ok, _view, html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      assert html =~ "Delete check-in"
    end

    test "shows Delete button for published checkin", %{conn: conn, published: published} do
      {:ok, _view, html} = live(conn, ~p"/checkins/#{published.id}/edit")
      assert html =~ "Delete check-in"
    end

    test "request_delete shows confirmation modal", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      render_click(view, "request_delete", %{})
      html = render(view)
      assert html =~ "Delete this check-in?"
    end

    test "the confirmation mentions replies only when a draft has some", %{
      conn: conn,
      draft: draft,
      person: person
    } do
      notice = "All replies to it will be deleted too."
      scope = Revix.People.Scope.for_person(person)

      asked = fn entry ->
        {:ok, view, html} = live(conn, ~p"/checkins/#{entry.id}/edit")
        refute html =~ notice
        render_click(view, "request_delete", %{})
      end

      refute asked.(draft) =~ notice

      comment = draft_comment_fixture(scope, draft)
      assert asked.(draft) =~ notice

      {:ok, view, _html} = live(conn, "/fr/checkins/#{draft.id}/edit")

      assert render_click(view, "request_delete", %{}) =~
               "Toutes les réponses seront aussi supprimées."

      {:ok, _} = Entries.tombstone_entry(comment)
      refute asked.(draft) =~ notice

      published = checkin_fixture(%{author_uri: person.uri, place_uri: draft.place_uri})
      comment_fixture(scope, published)
      refute asked.(published) =~ notice
    end

    test "confirm_delete keeps a draft published meanwhile", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      render_click(view, "request_delete", %{})

      draft
      |> Ecto.Changeset.change(
        published_at_utc: DateTime.utc_now(:second),
        published_at_local: NaiveDateTime.utc_now(:second),
        published_tz: "Etc/UTC"
      )
      |> Revix.Repo.update!()

      assert render_click(view, "confirm_delete", %{}) =~ "Could not delete check-in."
      assert Revix.Repo.get(Revix.Entries.Entry, draft.id)
    end

    test "cancel_delete hides modal", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      render_click(view, "request_delete", %{})
      render_click(view, "cancel_delete", %{})
      html = render(view)
      refute html =~ "Delete this check-in?"
    end

    test "confirm_delete hard-deletes draft checkin and redirects", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      render_click(view, "request_delete", %{})

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_delete", %{})

      assert {:error, :not_found} = Entries.get_local_checkin(draft.id)
    end

    test "published checkin: request_delete shows confirmation modal", %{
      conn: conn,
      published: published
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{published.id}/edit")
      render_click(view, "request_delete", %{})
      html = render(view)
      assert html =~ "Delete this check-in?"
    end

    test "published checkin: confirm_delete tombstones and redirects", %{
      conn: conn,
      published: published
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{published.id}/edit")
      render_click(view, "request_delete", %{})

      {:error, {:redirect, %{to: _path}}} = render_click(view, "confirm_delete", %{})

      {:ok, tombstoned} = Entries.get_local_checkin(published.id)
      assert tombstoned.tombstoned_at
    end
  end

  # ── View button ──────────────────────────────────────────────────────────────

  # Companions, tags and photo removal save right away; leaving afterward
  # must not warn about unsaved changes.
  describe "unsaved edits after changes that save right away" do
    setup :register_and_log_in_person

    setup %{person: person} do
      Revix.People.set_person_role(person, :contributor)
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      {:ok, checkin: checkin}
    end

    defp checkin_dirty?(view, value),
      do: has_element?(view, ~s(#edit-checkin-form[data-dirty="#{value}"]))

    test "stay clean", %{conn: conn, checkin: checkin} do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)
      other = person_fixture()

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      render_click(view, "add_companion", %{"uri" => other.uri})
      render_click(view, "remove_companion", %{"uri" => other.uri})
      render_click(view, "create_tag", %{"name" => "hiking"})
      [tag] = :sys.get_state(view.pid).socket.assigns.tags
      render_click(view, "remove_tag", %{"id" => tag.id})
      render_click(view, "request_remove_image", %{"image-id" => image.id})
      render_click(view, "confirm_remove_image", %{})

      assert checkin_dirty?(view, false)
    end

    test "drop a caption edit on a removed photo", %{conn: conn, checkin: checkin} do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "update_caption", %{
        "_target" => ["photo_caption", image.id],
        "photo_caption" => %{image.id => "Never saved"}
      })

      assert checkin_dirty?(view, true)

      render_click(view, "request_remove_image", %{"image-id" => image.id})
      render_click(view, "confirm_remove_image", %{})

      assert checkin_dirty?(view, false)
    end
  end

  describe "view button — draft checkin" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()

      draft =
        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: person.uri,
          content: "Draft content",
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      {:ok, draft: draft}
    end

    test "pending edits on a draft show no note about View", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")

      render_change(view, "validate", %{"checkin" => %{"content" => "Unsaved"}})

      assert has_element?(view, ~s(#edit-checkin-form[data-dirty="true"]))
      refute has_element?(view, "#pending-edits-note")
    end

    test "shows a View submit button and no guarded View button", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")
      assert has_element?(view, ~s(#edit-checkin-form button[name="action"][value="view"]))
      refute has_element?(view, "#view-entry")
    end

    test "View saves the draft and redirects to the show page", %{
      conn: conn,
      draft: draft,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")

      {:error, {:redirect, %{to: path}}} =
        view
        |> form("#edit-checkin-form", checkin: %{content: "Viewed content"})
        |> render_submit(%{action: "view"})

      {:ok, updated} = Entries.get_local_checkin(draft.id, scope)
      assert updated.content == "Viewed content"
      assert is_nil(updated.published_at_utc)
      assert path == RevixWeb.CanonicalRoutes.checkin_path(updated)
      assert {^path, %{"info" => "Draft saved."}} = assert_redirect(view)
    end

    test "Save as Draft still redirects back to the edit page", %{conn: conn, draft: draft} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{draft.id}/edit")

      {:error, {:redirect, %{to: path}}} =
        view
        |> form("#edit-checkin-form", checkin: %{content: "Saved content"})
        |> render_submit(%{action: "draft"})

      assert path == ~p"/checkins/#{draft.id}/edit"
    end
  end

  describe "view button — published checkin" do
    setup :register_and_log_in_person

    setup %{person: person} do
      place = place_fixture()

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: person.uri,
          content: "Line one\nLine two"
        })

      {:ok, checkin: checkin}
    end

    test "shows an enabled View button and no draft View submit", %{
      conn: conn,
      checkin: checkin
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
      assert has_element?(view, "#view-entry")
      refute has_element?(view, "#pending-edits-note")
      refute has_element?(view, ~s(button[name="action"][value="view"]))
    end

    test "View with no pending edits redirects to the show page", %{
      conn: conn,
      checkin: checkin
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      {:error, {:redirect, %{to: path}}} = view |> element("#view-entry") |> render_click()

      {:ok, loaded} = Entries.get_local_checkin(checkin.id)
      assert path == RevixWeb.CanonicalRoutes.checkin_path(loaded)
    end

    test "pending form edits explain why View is refused, and the server refuses it", %{
      conn: conn,
      checkin: checkin
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "validate", %{"checkin" => %{"content" => "Unsaved"}})
      assert has_element?(view, "#pending-edits-note", "Save or discard your changes")
      # A disabled button can't be focused or explain itself, so View stays enabled.
      refute has_element?(view, "#view-entry[disabled]")
      refute has_element?(view, "#view-entry[title]")

      html = view |> element("#view-entry") |> render_click()
      assert html =~ "Save or discard your changes first."

      {:ok, unchanged} = Entries.get_local_checkin(checkin.id)
      assert unchanged.content == "Line one\nLine two"
    end

    test "reverting the edit re-enables View", %{conn: conn, checkin: checkin} do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "validate", %{"checkin" => %{"content" => "Unsaved"}})
      render_change(view, "validate", %{"checkin" => %{"content" => "Line one\nLine two"}})

      refute has_element?(view, "#pending-edits-note")
    end

    test "browser CRLF line endings on untouched content don't count as edits", %{
      conn: conn,
      checkin: checkin
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "validate", %{"checkin" => %{"content" => "Line one\r\nLine two"}})

      refute has_element?(view, "#pending-edits-note")
    end

    test "editing a caption or alt text holds up View", %{conn: conn, checkin: checkin} do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "update_caption", %{
        "_target" => ["photo_caption", image.id],
        "photo_caption" => %{image.id => "New caption"}
      })

      assert has_element?(view, "#pending-edits-note")

      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "update_alt", %{
        "_target" => ["photo_alt", image.id],
        "photo_alt" => %{image.id => "New alt"}
      })

      assert has_element?(view, "#pending-edits-note")
    end

    test "reordering images holds up View only when the order changes", %{
      conn: conn,
      checkin: checkin
    } do
      first = image_fixture()
      second = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, first.id, 0)
      Revix.Media.attach_image_to_entry(checkin.id, second.id, 1)
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_click(view, "reorder_images", %{
        "order" => [%{"image_id" => first.id}, %{"image_id" => second.id}]
      })

      refute has_element?(view, "#pending-edits-note")

      render_click(view, "reorder_images", %{
        "order" => [%{"image_id" => second.id}, %{"image_id" => first.id}]
      })

      assert has_element?(view, "#pending-edits-note")
    end

    test "a pending upload holds up View until it is cancelled", %{
      conn: conn,
      checkin: checkin
    } do
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      upload =
        file_input(view, "#edit-checkin-form", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "pending.jpg",
            content: :binary.copy(<<0>>, 100),
            size: 100,
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "pending.jpg")
      # A browser sends the form's phx-change when a file is picked.
      view |> form("#edit-checkin-form") |> render_change()
      assert has_element?(view, "#pending-edits-note")

      [%{"ref" => ref}] = upload.entries
      render_click(view, "cancel_upload", %{"ref" => ref})
      refute has_element?(view, "#pending-edits-note")
    end

    test "changes that save immediately don't hold up View", %{
      conn: conn,
      checkin: checkin
    } do
      image = image_fixture()
      Revix.Media.attach_image_to_entry(checkin.id, image.id, 0)
      companion = person_fixture()
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      render_click(view, "add_companion", %{"uri" => companion.uri})
      render_click(view, "request_remove_image", %{"image-id" => image.id})
      render_click(view, "confirm_remove_image", %{})
      render_change(view, "validate", %{"checkin" => %{"content" => "Line one\nLine two"}})

      refute has_element?(view, "#pending-edits-note")
    end
  end
end
