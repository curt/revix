defmodule RevixWeb.EntryPublishLiveTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures

  alias Revix.Entries

  @draft_fields %{published_at_utc: nil, published_at_local: nil, published_tz: nil}

  defp mount_publish(conn, entry, person_token, extra \\ %{}) do
    session = Map.merge(%{"entry_id" => entry.id, "person_token" => person_token}, extra)
    {:ok, lv, html} = live_isolated(conn, RevixWeb.EntryPublishLive, session: session)
    Ecto.Adapters.SQL.Sandbox.allow(Revix.Repo, self(), lv.pid)
    pid = lv.pid

    on_exit(fn ->
      ref = Process.monitor(pid)
      Process.exit(pid, :shutdown)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        500 -> :ok
      end
    end)

    {:ok, lv, html}
  end

  defp sign_in(conn, person) do
    conn = log_in_person(conn, person)
    {conn, get_session(conn, :person_token)}
  end

  defp draft_checkin(author) do
    place = place_fixture(%{slug: "test-cafe"})
    checkin_fixture(Map.merge(@draft_fields, %{place_uri: place.uri, author_uri: author.uri}))
  end

  setup do
    %{author: person_fixture()}
  end

  describe "who sees the button" do
    test "the author of a draft post", %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri})
      {conn, token} = sign_in(conn, author)

      {:ok, lv, _html} = mount_publish(conn, post, token)

      assert has_element?(lv, "#publish-entry", "Publish…")
    end

    test "the author of a draft check-in", %{conn: conn, author: author} do
      checkin = draft_checkin(author)
      {conn, token} = sign_in(conn, author)

      {:ok, lv, _html} = mount_publish(conn, checkin, token)

      assert has_element?(lv, "#publish-entry", "Publish…")
    end

    test "not on a published entry", %{conn: conn, author: author} do
      post = post_fixture(%{author_uri: author.uri})
      {conn, token} = sign_in(conn, author)

      {:ok, lv, _html} = mount_publish(conn, post, token)

      refute has_element?(lv, "#publish-entry")
    end

    # The page never renders this LiveView for them; it must still refuse.
    test "not for another signed-in person", %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri, name: "Secret Draft"})
      {conn, token} = sign_in(conn, person_fixture())

      {:ok, lv, html} = mount_publish(conn, post, token)

      refute has_element?(lv, "#publish-entry")
      refute html =~ "Secret Draft"
      assert render_click(lv, "confirm_publish", %{})
      assert {:ok, %{published_at_utc: nil}} = Entries.get_entry(post.id)
    end

    test "not for a signed-out visitor", %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri})

      {:ok, lv, _html} = mount_publish(conn, post, nil)

      refute has_element?(lv, "#publish-entry")
    end

    test "not on a note", %{conn: conn, author: author} do
      place = place_fixture(%{slug: "note-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      note = comment_fixture(Revix.People.Scope.for_person(author), checkin)
      {conn, token} = sign_in(conn, author)

      {:ok, lv, _html} = mount_publish(conn, note, token)

      refute has_element?(lv, "#publish-entry")
    end

    test "not after the entry is deleted", %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri})
      {conn, token} = sign_in(conn, author)
      {:ok, _} = Entries.delete_entry(post)

      {:ok, lv, _html} = mount_publish(conn, post, token)

      refute has_element?(lv, "#publish-entry")
    end
  end

  test "speaks the page's locale", %{conn: conn, author: author} do
    post = draft_post_fixture(%{author_uri: author.uri})
    {conn, token} = sign_in(conn, author)

    {:ok, lv, _html} = mount_publish(conn, post, token, %{"locale" => "fr"})

    assert has_element?(lv, "#publish-entry", "Publier…")
  end

  describe "the confirmation" do
    setup %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri})
      {conn, token} = sign_in(conn, author)
      {:ok, lv, _html} = mount_publish(conn, post, token)
      %{lv: lv, post: post}
    end

    test "opens with the edit page's wording", %{lv: lv} do
      refute has_element?(lv, "#publish-entry-modal")

      lv |> element("#publish-entry") |> render_click()

      assert has_element?(lv, "#publish-entry-modal", "Publish this post?")
      assert has_element?(lv, "#publish-entry-modal", "you can't return it to draft")
    end

    test "cancel closes it and publishes nothing", %{lv: lv, post: post} do
      lv |> element("#publish-entry") |> render_click()
      lv |> element("#publish-entry-modal button", "Cancel") |> render_click()

      refute has_element?(lv, "#publish-entry-modal")
      assert {:ok, %{published_at_utc: nil}} = Entries.get_entry(post.id)
    end
  end

  test "a check-in's confirmation names a check-in", %{conn: conn, author: author} do
    checkin = draft_checkin(author)
    {conn, token} = sign_in(conn, author)
    {:ok, lv, _html} = mount_publish(conn, checkin, token)

    lv |> element("#publish-entry") |> render_click()

    assert has_element?(lv, "#publish-entry-modal", "Publish this check-in?")
  end

  describe "publishing" do
    test "a post takes the browser's zone", %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri})
      {conn, token} = sign_in(conn, author)
      conn = put_connect_params(conn, %{"timezone" => "America/Denver"})
      {:ok, lv, _html} = mount_publish(conn, post, token)

      lv |> element("#publish-entry") |> render_click()
      render_click(lv, "confirm_publish")

      {:ok, published} = Entries.get_entry(post.id)
      assert %DateTime{} = published.published_at_utc
      assert published.published_tz == "America/Denver"
      path = RevixWeb.LocalizedPaths.post_path(published)
      assert {^path, %{"info" => "Post published."}} = assert_redirect(lv)

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => post.id, "activity_type" => "Create"}
      )
    end

    test "a check-in", %{conn: conn, author: author} do
      checkin = draft_checkin(author)
      {conn, token} = sign_in(conn, author)
      {:ok, lv, _html} = mount_publish(conn, checkin, token)

      render_click(lv, "confirm_publish")

      {:ok, published} = Entries.get_local_checkin(checkin.id)
      assert %DateTime{} = published.published_at_utc
      path = RevixWeb.LocalizedPaths.checkin_path(published)
      assert {^path, %{"info" => "Check-in published."}} = assert_redirect(lv)

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Create"}
      )
    end

    test "not again once published elsewhere", %{conn: conn, author: author} do
      checkin = draft_checkin(author)
      {conn, token} = sign_in(conn, author)
      {:ok, lv, _html} = mount_publish(conn, checkin, token)
      {:ok, first} = Entries.publish_local_checkin(checkin)

      render_click(lv, "confirm_publish")

      {:ok, now} = Entries.get_local_checkin(checkin.id)
      path = RevixWeb.LocalizedPaths.checkin_path(now)
      assert {^path, %{"error" => "This draft couldn't be published."}} = assert_redirect(lv)
      assert now.published_at_utc == first.published_at_utc
      assert [_one] = all_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "a post published elsewhere stays on its page", %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri})
      {conn, token} = sign_in(conn, author)
      {:ok, lv, _html} = mount_publish(conn, post, token)

      {:ok, _} =
        Entries.publish_draft_post(
          post,
          %{"published_tz" => "Etc/UTC"},
          :user,
          &RevixWeb.CanonicalRoutes.post_url/1
        )

      render_click(lv, "confirm_publish")

      path = "/posts/#{post.id}"
      assert {^path, %{"error" => "This draft couldn't be published."}} = assert_redirect(lv)
    end

    test "a deleted check-in goes back to the check-ins", %{conn: conn, author: author} do
      checkin = draft_checkin(author)
      {conn, token} = sign_in(conn, author)
      {:ok, lv, _html} = mount_publish(conn, checkin, token)
      {:ok, _} = Entries.delete_entry(checkin)

      render_click(lv, "confirm_publish")

      assert {"/checkins", %{"error" => "This draft no longer exists."}} = assert_redirect(lv)
    end

    test "nothing once deleted", %{conn: conn, author: author} do
      post = draft_post_fixture(%{author_uri: author.uri})
      {conn, token} = sign_in(conn, author)
      {:ok, lv, _html} = mount_publish(conn, post, token)
      {:ok, _} = Entries.delete_entry(post)

      render_click(lv, "confirm_publish")

      assert {"/posts", %{"error" => "This draft no longer exists."}} = assert_redirect(lv)
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end
  end
end
