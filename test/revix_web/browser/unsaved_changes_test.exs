defmodule RevixWeb.Browser.UnsavedChangesTest do
  use RevixWeb.BrowserCase,
    async: true,
    parameterize: [%{browser_pool: :chromium}, %{browser_pool: :webkit}]

  import Revix.EntriesFixtures
  import Revix.MediaFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.TracesFixtures

  alias Revix.{Media, People}

  # Leave prompts are dismissed and reported to the test.
  @moduletag accept_dialogs: false

  # "View" navigates live (a confirm() prompt); the logo loads a page
  # (a beforeunload prompt).
  @logo {"header a[href='/']", "Revix"}

  defp signed_in(conn, role) do
    person = person_fixture()
    {:ok, person} = People.set_person_role(person, role)
    %{conn: sign_in(conn, person), person: person}
  end

  defp click_away(conn, {selector, text}, check) do
    test = self()

    prompt = fn _dialog ->
      send(test, :leave_prompt)
      :dismiss
    end

    with_dialog(conn, prompt, &(&1 |> click_link(selector, text) |> check.()))
  end

  defp assert_stays(conn, link, path) do
    click_away(conn, link, fn conn ->
      assert_receive :leave_prompt, timeout()
      assert_path(conn, path)
    end)
  end

  defp assert_leaves(conn, link, path) do
    conn = click_away(conn, link, &assert_path(&1, path))
    refute_received :leave_prompt
    conn
  end

  defp dirty(conn, form, value), do: assert_has(conn, "#{form}[data-dirty='#{value}']")

  describe "trace edit" do
    setup %{conn: conn} do
      %{conn: conn, person: person} = signed_in(conn, :contributor)
      trace = trace_fixture(%{author_uri: person.uri})
      on_exit(fn -> remove_trace_files(trace) end)

      edit = ~p"/traces/#{trace.id}/edit"
      %{conn: conn |> visit(edit) |> assert_live_connected(), trace: trace, edit: edit}
    end

    test "warns about an unsaved rename", %{conn: conn, edit: edit} do
      conn
      |> fill_in("Name", with: "Renamed")
      |> dirty("#trace-form", true)
      |> assert_stays({"a", "View"}, edit)
    end

    # The server never answers, so data-dirty stays false. The offline
    # flash can cover "View", so leave by the logo.
    test "warns about a rename typed while offline", %{conn: conn, edit: edit} do
      conn
      |> PhoenixTest.Playwright.evaluate("liveSocket.disconnect()")
      |> refute_has(".phx-connected")
      |> fill_in("Name", with: "Renamed offline")
      |> dirty("#trace-form", false)
      |> assert_stays(@logo, edit)
    end

    test "doesn't warn after saving", %{conn: conn, trace: trace} do
      conn
      |> fill_in("Name", with: "Renamed")
      |> click_button("Save")
      |> assert_has("#flash-info", text: "Trace saved.")
      |> click("#flash-info")
      |> refute_has("#flash-info")
      |> dirty("#trace-form", false)
      |> assert_leaves({"a", "View"}, ~p"/traces/#{trace.id}")
    end

    test "doesn't warn after undoing a rename", %{conn: conn, trace: trace} do
      conn
      |> fill_in("Name", with: "Renamed")
      |> dirty("#trace-form", true)
      |> fill_in("Name", with: trace.name)
      |> dirty("#trace-form", false)
      |> assert_leaves({"a", "View"}, ~p"/traces/#{trace.id}")
    end
  end

  describe "place edit" do
    setup %{conn: conn} do
      %{conn: conn} = signed_in(conn, :owner)
      place = place_fixture(%{name: "Linked", osm_type: :node, osm_id: 123})

      edit = ~p"/places/#{place.id}/edit"
      %{conn: conn |> visit(edit) |> assert_live_connected(), edit: edit}
    end

    test "keeps a rename through an unlink and warns about it", %{conn: conn, edit: edit} do
      conn
      |> fill_in("Name", with: "Renamed")
      |> dirty("#place-edit-form", true)
      |> click_button("Unlink")
      |> refute_has("button", text: "Unlink")
      |> assert_has("input", label: "Name", value: "Renamed")
      |> dirty("#place-edit-form", true)
      |> assert_stays(@logo, edit)
    end

    test "doesn't warn after an undone rename and an unlink", %{conn: conn} do
      conn
      |> fill_in("Name", with: "Renamed")
      |> dirty("#place-edit-form", true)
      |> fill_in("Name", with: "Linked")
      |> dirty("#place-edit-form", false)
      |> click_button("Unlink")
      |> refute_has("button", text: "Unlink")
      |> dirty("#place-edit-form", false)
      |> assert_leaves(@logo, "/")
    end
  end

  describe "removing a photo with an unsaved caption" do
    test "check-in edit doesn't warn", %{conn: conn} do
      %{conn: conn, person: person} = signed_in(conn, :contributor)
      checkin = checkin_fixture(%{place_uri: place_fixture().uri, author_uri: person.uri})

      remove_captioned_photo(
        conn,
        checkin,
        ~p"/checkins/#{checkin.id}/edit",
        "#edit-checkin-form"
      )
    end

    test "post edit doesn't warn", %{conn: conn} do
      %{conn: conn, person: person} = signed_in(conn, :owner)
      post = draft_post_fixture(%{author_uri: person.uri})

      remove_captioned_photo(conn, post, ~p"/posts/#{post.id}/edit", "#edit-post-form")
    end
  end

  defp remove_captioned_photo(conn, entry, edit, form) do
    image = image_fixture()
    Media.attach_image_to_entry(entry.id, image.id, 0)
    caption = "textarea[name='photo_caption[#{image.id}]']"

    conn
    |> visit(edit)
    |> assert_live_connected()
    |> type(caption, "Never saved")
    |> dirty(form, true)
    |> click("button[aria-label='Remove photo']")
    |> click_button("dialog[open] button", "Remove")
    |> refute_has(caption)
    |> dirty(form, false)
    |> assert_leaves(@logo, "/")
  end
end
