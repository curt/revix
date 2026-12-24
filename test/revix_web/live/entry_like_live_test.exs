defmodule RevixWeb.EntryLikeLiveTest do
  use RevixWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures

  alias Revix.Likes
  alias Revix.Repo

  defp mount_entry_like(conn, entry, person_token \\ nil, locale \\ "en") do
    session = %{
      "entry_uri" => entry.uri,
      "entry_author_uri" => entry.author_uri,
      "person_token" => person_token,
      "locale" => locale
    }

    {:ok, lv, html} = live_isolated(conn, RevixWeb.EntryLikeLive, session: session)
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

  setup do
    place = place_fixture(%{slug: "test-place"})
    checkin = checkin_fixture(%{place_uri: place.uri})
    %{place: place, checkin: checkin}
  end

  describe "mount after the entry is deleted" do
    test "renders nothing", %{conn: conn, checkin: checkin} do
      conn = log_in_person(conn, person_fixture())
      token = get_session(conn, :person_token)
      {:ok, _} = Revix.Entries.delete_entry(checkin)

      {:ok, lv, html} = mount_entry_like(conn, checkin, token)

      refute html =~ "entry-like-section"
      refute render(lv) =~ "entry-like-section"
    end
  end

  # ── Unauthenticated mount ────────────────────────────────────────────────────

  describe "unauthenticated mount" do
    test "renders without a Like button", %{conn: conn, checkin: checkin} do
      {:ok, _lv, html} = mount_entry_like(conn, checkin)
      refute html =~ "phx-click=\"like\""
      refute html =~ "phx-click=\"unlike\""
    end

    test "shows liker avatars when likes exist", %{conn: conn, checkin: checkin} do
      liker_scope = person_scope_fixture()

      {:ok, _} =
        Likes.like_entry(liker_scope, checkin.uri, "UTC", checkin.uri)

      {:ok, _lv, html} = mount_entry_like(conn, checkin)
      assert html =~ liker_scope.person.id
    end

    test "renders nothing extra when no likes", %{conn: conn, checkin: checkin} do
      {:ok, _lv, html} = mount_entry_like(conn, checkin)
      refute html =~ "avatar"
    end
  end

  # ── Authenticated mount ──────────────────────────────────────────────────────

  describe "authenticated mount" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, person: person, token: token}
    end

    test "renders Like button for non-author", %{conn: conn, checkin: checkin, token: token} do
      {:ok, _lv, html} = mount_entry_like(conn, checkin, token)
      assert html =~ "Like"
      assert html =~ "phx-click=\"like\""
    end

    test "names the button in French", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token, "fr")

      assert has_element?(lv, "button[aria-label='J’aime']", "J’aime")

      lv |> element("button[phx-click='like']") |> render_click()
      assert has_element?(lv, "button[aria-label='Je n’aime plus']", "Je n’aime plus")
    end

    test "renders Unlike button when already liked", %{
      conn: conn,
      checkin: checkin,
      token: token,
      person: person
    } do
      scope = Revix.People.Scope.for_person(person)

      {:ok, _} =
        Likes.like_entry(scope, checkin.uri, "UTC", checkin.uri)

      {:ok, _lv, html} = mount_entry_like(conn, checkin, token)
      assert html =~ "Unlike"
      assert html =~ "phx-click=\"unlike\""
    end

    test "author cannot like their own entry", %{conn: conn} do
      author = person_fixture()
      author_conn = log_in_person(conn, author)
      author_token = get_session(author_conn, :person_token)

      author_checkin = checkin_fixture(%{author_uri: author.uri})

      {:ok, _lv, html} = mount_entry_like(author_conn, author_checkin, author_token)
      assert html =~ "disabled"
    end
  end

  # ── like / unlike events ─────────────────────────────────────────────────────

  describe "like / unlike" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, person: person, token: token, scope: scope}
    end

    test "like event creates a like and shows Unlike button", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      lv |> element("button[phx-click='like']") |> render_click()
      html = render(lv)

      assert Likes.count_active_likes(checkin.uri) == 1
      assert html =~ "Unlike"
    end

    test "a failed like says so until one works", %{conn: conn, checkin: checkin, token: token} do
      # A blank URI finds its entry, but makes the like invalid.
      set_uri = fn uri ->
        Repo.update_all(from(e in Revix.Entries.Entry, where: e.id == ^checkin.id),
          set: [uri: uri]
        )
      end

      set_uri.(" ")
      {:ok, lv, _html} = mount_entry_like(conn, %{checkin | uri: " "}, token)
      refute has_element?(lv, "#like-error")

      lv |> element("button[phx-click='like']") |> render_click()
      assert has_element?(lv, "#like-error[role=alert]", "Could not like entry.")
      assert Repo.aggregate(Likes.Like, :count) == 0

      :sys.replace_state(lv.pid, fn state ->
        put_in(state.socket.assigns.entry_uri, checkin.uri)
      end)

      lv |> element("button[phx-click='like']") |> render_click()
      refute has_element?(lv, "#like-error")
    end

    test "unlike event removes the like", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      {:ok, _} =
        Likes.like_entry(scope, checkin.uri, "UTC", checkin.uri)

      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      lv |> element("button[phx-click='unlike']") |> render_click()
      render(lv)

      assert Likes.count_active_likes(checkin.uri) == 0
    end
  end

  describe "blocking a remote liker" do
    @liker_uri "https://remote.example.com/users/alice"

    setup %{conn: conn, checkin: checkin} do
      {:ok, _} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: @liker_uri,
          public_key: "fake-key",
          username: "alice",
          display_name: "Alice"
        })

      {:ok, remote_like} =
        Likes.Inbound.upsert_like(%{
          author_uri: @liker_uri,
          object_uri: checkin.uri,
          like_uri: "#{@liker_uri}/likes/1"
        })

      local_scope = person_scope_fixture()
      {:ok, local_like} = Likes.like_entry(local_scope, checkin.uri, "UTC", checkin.uri)

      %{conn: conn, remote_like: remote_like, local_like: local_like}
    end

    defp sign_in_as(conn, role) do
      person = person_fixture()
      {:ok, _} = Revix.People.set_person_role(person, role)
      conn = log_in_person(conn, person)
      {conn, get_session(conn, :person_token)}
    end

    test "the owner sees the stack, and opens it to block a remote liker but not a local one",
         %{
           conn: conn,
           checkin: checkin,
           remote_like: remote_like,
           local_like: local_like
         } do
      {conn, token} = sign_in_as(conn, :owner)
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      assert has_element?(lv, "#show-all-likers[aria-expanded=false] #like-avatars")
      # The stack sits inside a button, so its avatars must not be links.
      refute has_element?(lv, "#show-all-likers a")
      assert count_block_buttons(lv) == 0

      lv |> element("#show-all-likers") |> render_click()

      assert has_element?(lv, "#block-liker-#{remote_like.id}")
      refute has_element?(lv, "#block-liker-#{local_like.id}")
      refute has_element?(lv, "#like-avatars")

      lv |> element("#block-liker-#{remote_like.id}") |> render_click()
      assert has_element?(lv, "#liker-block-dialog-modal", @liker_uri)

      lv |> element("#liker-block-dialog-modal .btn-error") |> render_click()

      assert [%{kind: :user, value: @liker_uri}] = Revix.Blocks.list_blocks()
    end

    defp remote_likers!(checkin, count) do
      for n <- 1..count do
        uri = "https://remote#{n}.example.com/users/liker"

        {:ok, _} =
          Revix.Federation.Actors.upsert_remote_person(%{
            uri: uri,
            public_key: "fake-key",
            username: "liker#{n}"
          })

        {:ok, _} =
          Likes.Inbound.upsert_like(%{
            author_uri: uri,
            object_uri: checkin.uri,
            like_uri: "#{uri}/likes/1"
          })
      end
    end

    defp count_block_buttons(lv) do
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[id^=block-liker-]")
      |> Enum.count()
    end

    test "the owner can open every liker, past the first five, and close the list again", %{
      conn: conn,
      checkin: checkin
    } do
      remote_likers!(checkin, 5)
      {conn, token} = sign_in_as(conn, :owner)
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      assert has_element?(lv, "#like-avatars [data-overflow]", "+2")
      refute has_element?(lv, "#show-all-likers[phx-mounted]")

      lv |> element("#show-all-likers") |> render_click()

      # Seven likes in all; one is local.
      assert count_block_buttons(lv) == 6
      refute has_element?(lv, "#show-all-likers")
      assert has_element?(lv, "#hide-all-likers[phx-mounted]")

      lv |> element("#hide-all-likers") |> render_click()

      assert count_block_buttons(lv) == 0
      # Focus goes back to the stack it was opened from.
      assert has_element?(lv, "#show-all-likers[phx-mounted] #like-avatars")
    end

    test "someone who isn't the owner sees a plain stack with a count of the rest", %{
      conn: conn,
      checkin: checkin
    } do
      remote_likers!(checkin, 5)
      {conn, token} = sign_in_as(conn, :user)
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      refute has_element?(lv, "#show-all-likers")
      assert has_element?(lv, "#like-avatars [data-overflow]", "+2")

      lv |> render_click("show_all_likers", %{})
      assert count_block_buttons(lv) == 0
      assert has_element?(lv, "#like-avatars [data-overflow]", "+2")
    end

    test "the stack lists likers first come, first served", %{
      conn: conn,
      checkin: checkin,
      remote_like: remote_like,
      local_like: local_like
    } do
      for {like, at} <- [
            {local_like, ~U[2026-01-01 00:00:00Z]},
            {remote_like, ~U[2026-01-02 00:00:00Z]}
          ] do
        like |> Ecto.Changeset.change(published_at_utc: at) |> Revix.Repo.update!()
      end

      {:ok, lv, _html} = mount_entry_like(conn, checkin)

      hrefs =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#like-avatars a")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "href"))

      local = Revix.Repo.preload(local_like, :author).author
      remote = Revix.Repo.preload(remote_like, :author).author
      assert hrefs == [local.url, remote.url]
    end

    test "someone who isn't the owner sees no Block control", %{
      conn: conn,
      checkin: checkin,
      remote_like: remote_like
    } do
      {conn, token} = sign_in_as(conn, :user)
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      refute has_element?(lv, "#block-liker-#{remote_like.id}")
    end
  end

  # ── real-time updates ────────────────────────────────────────────────────────

  describe "real-time PubSub updates" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, person: person, token: token, scope: scope}
    end

    test "entry_liked broadcast updates the liker avatars", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      liker_scope = person_scope_fixture()

      {:ok, _} =
        Likes.like_entry(liker_scope, checkin.uri, "UTC", checkin.uri)

      send(lv.pid, {:entry_liked, checkin.uri, liker_scope.person.uri})
      html = render(lv)

      assert html =~ liker_scope.person.id
    end

    test "entry_unliked broadcast removes the liker avatar", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      liker_scope = person_scope_fixture()

      {:ok, _} =
        Likes.like_entry(liker_scope, checkin.uri, "UTC", checkin.uri)

      {:ok, lv, html} = mount_entry_like(conn, checkin, token)
      assert html =~ liker_scope.person.id

      lv |> element("button[phx-click='like']") |> render_click()

      Likes.unlike_entry(liker_scope, checkin.uri, checkin.uri)
      send(lv.pid, {:entry_unliked, checkin.uri, liker_scope.person.uri})
      html = render(lv)

      refute html =~ liker_scope.person.id
    end
  end

  describe "browser time zone from connect params" do
    setup %{conn: conn} do
      conn = log_in_person(conn, person_fixture())
      %{conn: conn, token: get_session(conn, :person_token)}
    end

    test "a like takes the browser zone without a set_timezone event", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      conn = put_connect_params(conn, %{"timezone" => "America/Denver"})
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      lv |> element("button[phx-click='like']") |> render_click()
      render(lv)

      assert [like] = Likes.get_active_likes_for_entry(checkin.uri)
      assert like.published_tz == "America/Denver"

      assert like.published_at_local ==
               like.published_at_utc
               |> DateTime.shift_zone!("America/Denver")
               |> DateTime.to_naive()
    end

    test "an unknown zone falls back to Etc/UTC instead of crashing", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      conn = put_connect_params(conn, %{"timezone" => "Not/A_Zone"})
      {:ok, lv, _html} = mount_entry_like(conn, checkin, token)

      lv |> element("button[phx-click='like']") |> render_click()
      render(lv)

      assert [%{published_tz: "Etc/UTC"}] = Likes.get_active_likes_for_entry(checkin.uri)
    end
  end
end
