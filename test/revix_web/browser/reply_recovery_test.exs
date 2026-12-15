defmodule RevixWeb.Browser.ReplyRecoveryTest do
  use RevixWeb.BrowserCase,
    async: true,
    parameterize: [%{browser_pool: :chromium}, %{browser_pool: :webkit}]

  import Ecto.Query
  import Revix.EntriesFixtures
  import Revix.MediaFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.People
  alias Revix.People.{PersonToken, Scope}
  alias Revix.Repo

  setup do
    person = person_fixture()
    checkin = checkin_fixture(%{place_uri: place_fixture().uri})
    %{person: person, checkin: checkin}
  end

  defp open_page(conn, person, checkin) do
    conn
    |> sign_in(person)
    |> visit(~p"/checkins/#{checkin.id}")
    |> assert_live_connected()
  end

  # The page has other LiveViews; wait for the conversation's own rejoin,
  # which LiveView finishes only after recovering its forms.
  defp reconnect(conn) do
    conn
    |> drop_and_restore_socket()
    |> assert_has("[data-phx-session].phx-connected:has(#composer-form)")
  end

  # The dialog fades in from hidden, so refute_has, which checks visibility,
  # passes while it opens. Recovery is done once reconnect/1 returns.
  defp refute_dialog(conn) do
    PhoenixTest.Playwright.evaluate(conn, "!!document.getElementById(\"composer\")", &refute/1)
  end

  defp type_reply(conn, label, text) do
    conn
    |> assert_has("dialog#composer[open]")
    |> fill_in("#composer-content", label, with: text)
  end

  test "reopens a reply to the entry with its text", %{
    conn: conn,
    person: person,
    checkin: checkin
  } do
    conn
    |> open_page(person, checkin)
    |> click("#reply-to-entry")
    |> type_reply("Reply", "Typed before the tab went to sleep")
    |> reconnect()
    |> assert_has("dialog#composer[open]")
    |> assert_has("#composer-content", value: "Typed before the tab went to sleep")
  end

  test "reopens a reply to a reply with its quote", %{
    conn: conn,
    person: person,
    checkin: checkin
  } do
    note = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Quoted reply"})

    conn
    |> open_page(person, checkin)
    |> click("#reply-to-#{note.id}")
    |> type_reply("Reply", "Answering the quote")
    |> reconnect()
    |> assert_has("#composer-parent", text: "Quoted reply")
    |> assert_has("#composer-content", value: "Answering the quote")
  end

  test "reopens an edit of your reply", %{conn: conn, person: person, checkin: checkin} do
    mine = comment_fixture(Scope.for_person(person), checkin, %{"content" => "First draft"})

    conn
    |> open_page(person, checkin)
    |> click("#edit-note-#{mine.id}")
    |> type_reply("Edit reply", "Second draft")
    |> reconnect()
    |> assert_has("dialog#composer[open]", text: "Edit reply")
    |> assert_has("#composer-content", value: "Second draft")
  end

  # The socket can drop after a save lands but before its reply does.
  test "doesn't reopen a reply that was already sent", %{
    conn: conn,
    person: person,
    checkin: checkin
  } do
    conn = conn |> open_page(person, checkin) |> click("#reply-to-entry")
    conn = type_reply(conn, "Reply", "Sent just before the drop")

    comment_fixture(Scope.for_person(person), checkin, %{"content" => "Sent just before the drop"})

    conn
    |> reconnect()
    |> refute_dialog()
  end

  test "says photos being added were dropped", %{conn: conn, person: person, checkin: checkin} do
    {:ok, person} = People.set_person_role(person, :contributor)

    conn
    |> open_page(person, checkin)
    |> click("#reply-to-entry")
    |> type_reply("Reply", "With a photo")
    |> upload("Add photos", "test/support/fixtures/test.jpg")
    |> assert_has("button[aria-label='Cancel upload of test.jpg']")
    |> reconnect()
    |> assert_has("#composer-content", value: "With a photo")
    |> assert_has("#composer-photos-dropped")
  end

  test "keeps an edit's photos marked for removal", %{
    conn: conn,
    person: person,
    checkin: checkin
  } do
    mine = comment_fixture(Scope.for_person(person), checkin, %{"content" => "With a photo"})
    image = image_fixture(%{author_uri: person.uri})
    entry_image_fixture(%{entry_id: mine.id, image_id: image.id})

    conn
    |> open_page(person, checkin)
    |> click("#edit-note-#{mine.id}")
    |> type_reply("Edit reply", "Without the photo")
    |> click_button("Remove photo 1")
    |> assert_has("#edit-image-#{image.id}[data-removed=true]")
    |> reconnect()
    |> assert_has("#composer-content", value: "Without the photo")
    |> assert_has("#edit-image-#{image.id}[data-removed=true]")
  end

  test "says why the text is gone on a reply's page when the session ended", %{
    conn: conn,
    person: person,
    checkin: checkin
  } do
    note = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Reply here"})

    conn =
      conn
      |> sign_in(person)
      |> visit(~p"/notes/#{note.id}")
      |> assert_live_connected()
      |> click("#reply-to-#{note.id}")
      |> type_reply("Reply", "Typed before signing out elsewhere")

    Repo.delete_all(from t in PersonToken, where: t.person_id == ^person.id)

    conn
    |> drop_and_restore_socket()
    |> assert_has("#conversation-notice", text: "You must sign in to do that.")
  end

  test "keeps a closed dialog closed", %{conn: conn, person: person, checkin: checkin} do
    conn
    |> open_page(person, checkin)
    |> reconnect()
    |> refute_dialog()
    |> refute_has("#conversation-notice", text: "sign in")
  end

  test "says why the text is gone when the session ended", %{
    conn: conn,
    person: person,
    checkin: checkin
  } do
    conn = conn |> open_page(person, checkin) |> click("#reply-to-entry")
    conn = type_reply(conn, "Reply", "Typed before signing out elsewhere")

    Repo.delete_all(from t in PersonToken, where: t.person_id == ^person.id)

    conn
    |> reconnect()
    |> assert_has("#conversation-notice", text: "You must sign in to do that.")
    |> refute_dialog()
  end
end
