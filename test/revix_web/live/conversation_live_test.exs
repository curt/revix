defmodule RevixWeb.ConversationLiveTest do
  use RevixWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures

  alias Revix.Entries
  alias Revix.Likes
  alias Revix.People

  # Mounts the embedded ConversationLive via live_isolated so tests can send
  # events directly without navigating to the full page.
  defp mount_conversation(conn, focus, person_token \\ nil, extra \\ %{}) do
    session = Map.merge(%{"focus_uri" => focus.uri, "person_token" => person_token}, extra)
    {:ok, lv, html} = live_isolated(conn, RevixWeb.ConversationLive, session: session)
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

  defp sign_in(conn, role \\ :user) do
    person = person_fixture()
    {:ok, person} = People.set_person_role(person, role)
    conn = log_in_person(conn, person)
    {conn, get_session(conn, :person_token), People.Scope.for_person(person)}
  end

  defp open_reply(lv, %Entries.Entry{type: :note} = note),
    do: lv |> element("#reply-to-#{note.id}") |> render_click()

  defp open_reply(lv, _entry), do: lv |> element("#reply-to-entry") |> render_click()

  defp published_at!(entry, at) do
    entry |> Ecto.Changeset.change(published_at_utc: at) |> Revix.Repo.update!()
  end

  defp open_editor(lv, note), do: lv |> element("#edit-note-#{note.id}") |> render_click()

  defp submit_composer(lv, content) do
    lv |> form("#composer-form", %{content: content}) |> render_submit()
    render(lv)
  end

  defp upload_photo(lv, name \\ "photo.jpg") do
    upload_file(lv, name, File.read!("test/support/fixtures/test.jpg"))
  end

  defp upload_file(lv, name, content, percent \\ 100) do
    lv
    |> file_input("#composer-form", :images, [
      %{
        last_modified: 1_594_171_879_000,
        name: name,
        content: content,
        size: byte_size(content),
        type: "image/jpeg"
      }
    ])
    |> render_upload(name, percent)
  end

  defp remote_note(checkin, slug, parent_uri, attrs \\ %{}) do
    {:ok, note} =
      Entries.Inbound.create_inbound_note(
        Map.merge(
          %{
            uri: "https://remote.example.com/notes/#{slug}",
            url: "https://remote.example.com/notes/#{slug}",
            author_uri: "https://remote.example.com/users/alice",
            content_html: "<p>#{slug}</p>",
            in_reply_to_uri: parent_uri,
            context: checkin.context,
            published_at_utc: ~U[2024-01-01 10:00:00Z]
          },
          attrs
        )
      )

    note
  end

  defp dom_ids(lv, selector) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("id")
  end

  # Routes the LiveView's image writes through Revix.MediaMock (backed by the
  # real Revix.Media) and, at each attach, tells the test which activity types
  # already have a DeliverEntryWorker job for that entry — so a test can prove
  # delivery is enqueued only after the images are attached.
  defp report_delivery_jobs_at_attach(lv) do
    test_pid = self()
    Application.put_env(:revix, :media_impl, Revix.MediaMock)
    on_exit(fn -> Application.delete_env(:revix, :media_impl) end)

    Mox.stub(Revix.MediaMock, :create_image, &Revix.Media.create_image/1)
    Mox.stub(Revix.MediaMock, :update_image, &Revix.Media.update_image/2)

    Mox.stub(Revix.MediaMock, :attach_image_to_entry, fn entry_id, image_id, position ->
      activity_types =
        Revix.Repo.all(
          from(j in Oban.Job,
            where:
              j.worker == "Revix.Workers.DeliverEntryWorker" and
                fragment("?->>'entry_id'", j.args) == ^entry_id,
            select: fragment("?->>'activity_type'", j.args)
          )
        )

      send(test_pid, {:delivery_jobs_at_attach, activity_types})
      Revix.Media.attach_image_to_entry(entry_id, image_id, position)
    end)

    Mox.allow(Revix.MediaMock, self(), lv.pid)
  end

  setup do
    place = place_fixture(%{slug: "test-place"})
    checkin = checkin_fixture(%{place_uri: place.uri})
    %{place: place, checkin: checkin}
  end

  # ── Signed out ─────────────────────────────────────────────────────────────

  describe "signed out, entry in focus" do
    test "links Reply to sign-in with the page to return to", %{conn: conn, checkin: checkin} do
      {:ok, _lv, html} =
        mount_conversation(conn, checkin, nil, %{"return_to" => "/checkins/x/y"})

      assert html =~ ~s(href="/people/signin?return_to=%2Fcheckins%2Fx%2Fy")

      assert [{"a", _, _} = link] =
               html
               |> LazyHTML.from_fragment()
               |> LazyHTML.query("#conversation-sign-in")
               |> LazyHTML.to_tree()

      assert {"rel", "nofollow"} in elem(link, 1)
    end

    test "links to plain sign-in when no return path is given", %{conn: conn, checkin: checkin} do
      {:ok, _lv, html} = mount_conversation(conn, checkin)

      assert html =~ ~s(href="/people/signin")
      refute html =~ "return_to"
    end

    test "says Reply, with no count, whether or not there are replies", %{
      conn: conn,
      checkin: checkin
    } do
      label = fn lv ->
        lv
        |> element("#conversation-sign-in")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.trim()
      end

      {:ok, lv, _html} = mount_conversation(conn, checkin)
      assert label.(lv) == "Reply"

      comment_fixture(person_scope_fixture(), checkin)
      comment_fixture(person_scope_fixture(), checkin)
      {:ok, lv, _html} = mount_conversation(conn, checkin)
      assert label.(lv) == "Reply"
    end

    test "stacks the repliers' avatars", %{conn: conn, checkin: checkin} do
      scope = person_scope_fixture()
      comment_fixture(scope, checkin, %{"content" => "Hello"})

      {:ok, lv, _html} = mount_conversation(conn, checkin)
      assert has_element?(lv, "#reply-avatars a[href='#{scope.person.url}']")
    end

    test "leaves the authors of deleted replies out of the avatars", %{
      conn: conn,
      checkin: checkin
    } do
      gone_scope = person_scope_fixture()
      {:ok, _} = Entries.tombstone_entry(comment_fixture(gone_scope, checkin))

      {:ok, _lv, html} = mount_conversation(conn, checkin)

      refute html =~ gone_scope.person.id
    end

    test "never shows reply text, rows, or reply buttons", %{conn: conn, checkin: checkin} do
      comment_fixture(person_scope_fixture(), checkin, %{"content" => "Secret reply"})
      remote_note(checkin, "remote-secret", checkin.uri)

      {:ok, lv, html} = mount_conversation(conn, checkin)

      refute html =~ "Secret reply"
      refute html =~ "remote-secret"
      refute has_element?(lv, "#conversation-replies")
      refute has_element?(lv, "#reply-to-entry")
    end
  end

  describe "signed out, note in focus" do
    test "renders nothing, local or remote", %{conn: conn, checkin: checkin} do
      local = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Local text"})
      remote = remote_note(checkin, "remote-text", checkin.uri)

      {:ok, _lv, html} = mount_conversation(conn, local)
      refute html =~ "Local text"
      refute html =~ "conversation"

      {:ok, _lv, html} = mount_conversation(conn, remote)
      refute html =~ "remote-text"
      refute html =~ "conversation"
    end
  end

  describe "mount under a root the viewer may not see" do
    test "renders nothing for a non-follower; the author sees it", %{conn: conn} do
      {author_conn, author_token, author_scope} = sign_in(conn)
      root = post_fixture(%{author_uri: author_scope.person.uri, visibility: :followers})
      comment = comment_fixture(author_scope, root, %{"content" => "Hidden text"})

      {conn, token, _scope} = sign_in(conn)
      {:ok, lv, _html} = mount_conversation(conn, comment, token)
      refute render(lv) =~ "Hidden text"

      {:ok, lv, _html} = mount_conversation(author_conn, comment, author_token)
      assert render(lv) =~ "Hidden text"
    end
  end

  describe "mount on a reply to an erased comment" do
    test "shows it in its post's conversation", %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      reply = draft_comment_fixture(scope, erased_comment_fixture(scope, post_fixture()))

      {:ok, lv, _html} = mount_conversation(conn, reply, token)

      assert has_element?(lv, "#note-#{reply.id}[data-focused-note]")
      assert has_element?(lv, "#reply-to-#{reply.id}")
    end
  end

  describe "mount after the focus is gone" do
    test "renders nothing for a signed-out viewer", %{conn: conn, checkin: checkin} do
      {:ok, _} = Entries.delete_entry(checkin)

      {:ok, lv, html} = mount_conversation(conn, checkin)

      refute html =~ "conversation"
      refute render(lv) =~ "conversation"
    end

    test "renders nothing for a signed-in viewer", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn)
      {:ok, _} = Entries.delete_entry(checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      refute render(lv) =~ "conversation"
    end

    test "renders nothing for a note caught in a reply cycle", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn)
      looped = remote_note(checkin, "loop", "https://remote.example.com/notes/loop")

      {:ok, _lv, html} = mount_conversation(conn, looped, token)

      refute html =~ "conversation"
    end

    test "shows a remote note whose parent was never fetched as its own root", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn)
      lost = remote_note(checkin, "lost", "https://remote.example.com/notes/never-fetched")

      {:ok, lv, _html} = mount_conversation(conn, lost, token)

      assert has_element?(lv, "#note-#{lost.id}[data-focused-note]")
      refute has_element?(lv, "#conversation-root")
    end
  end

  describe "a draft root" do
    test "shows nothing to someone other than its author", %{conn: conn} do
      draft = draft_post_fixture()
      {conn, token, _scope} = sign_in(conn)

      {:ok, _lv, html} = mount_conversation(conn, draft, token)

      refute html =~ "conversation"
      refute html =~ "reply-to-entry"
    end

    test "offers its author no way to reply", %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      draft = draft_post_fixture(%{author_uri: scope.person.uri})
      comment = draft_comment_fixture(scope, draft)

      {:ok, lv, _html} = mount_conversation(conn, draft, token)
      refute has_element?(lv, "#reply-to-entry")
      assert has_element?(lv, "#note-#{comment.id}")
      refute has_element?(lv, "#reply-to-#{comment.id}")
      assert has_element?(lv, "#edit-note-#{comment.id}")
      assert has_element?(lv, "#delete-note-#{comment.id}")

      for parent <- [draft, comment] do
        render_click(lv, "open_composer", %{"parent_uri" => parent.uri})
        refute has_element?(lv, "#composer")
      end

      {:ok, lv, _html} = mount_conversation(conn, comment, token)
      assert has_element?(lv, "#note-#{comment.id}[data-focused-note]")
      refute has_element?(lv, "#reply-to-#{comment.id}")
    end
  end

  # ── Signed in, entry in focus ──────────────────────────────────────────────

  describe "signed in, entry in focus" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    test "offers Reply without a count, beside a stack of repliers first come, first served",
         %{conn: conn, checkin: checkin, token: token} do
      first = person_scope_fixture()
      second = person_scope_fixture()
      gone = person_scope_fixture()

      for {scope, at} <- [
            {second, ~U[2026-01-02 00:00:00Z]},
            {first, ~U[2026-01-01 00:00:00Z]},
            {first, ~U[2026-01-03 00:00:00Z]}
          ] do
        scope |> comment_fixture(checkin) |> published_at!(at)
      end

      {:ok, _} = Entries.tombstone_entry(comment_fixture(gone, checkin))

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      refute lv |> element("#reply-to-entry") |> render() =~ "·"

      hrefs =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#reply-avatars a")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "href"))

      assert hrefs == [first.person.url, second.person.url]
    end

    test "shows no reply stack when there are no replies", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#reply-to-entry")
      refute has_element?(lv, "#reply-avatars")
    end

    test "shows reply text", %{conn: conn, checkin: checkin, token: token} do
      comment_fixture(person_scope_fixture(), checkin, %{"content" => "A reply"})

      {:ok, _lv, html} = mount_conversation(conn, checkin, token)
      assert html =~ "A reply"
    end

    test "has no rows and no end marker when there are no replies", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert dom_ids(lv, "#conversation-replies li") == []
      refute has_element?(lv, "#conversation-end")
    end

    test "lists replies depth-first, oldest sibling first", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      a = remote_note(checkin, "a", checkin.uri, %{published_at_utc: ~U[2024-01-01 10:00:00Z]})
      b = remote_note(checkin, "b", checkin.uri, %{published_at_utc: ~U[2024-01-01 10:05:00Z]})
      a1 = remote_note(checkin, "a1", a.uri, %{published_at_utc: ~U[2024-01-01 10:10:00Z]})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert dom_ids(lv, "#conversation-replies > li") ==
               ["note-#{a.id}", "note-#{a1.id}", "note-#{b.id}"]

      assert has_element?(lv, "#conversation-end", "End of the conversation")
    end

    test "draws a thread line to a reply right below, and names a parent further up", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      a = remote_note(checkin, "a", checkin.uri, %{published_at_utc: ~U[2024-01-01 10:00:00Z]})
      a1 = remote_note(checkin, "a1", a.uri, %{published_at_utc: ~U[2024-01-01 10:01:00Z]})
      a2 = remote_note(checkin, "a2", a.uri, %{published_at_utc: ~U[2024-01-01 10:02:00Z]})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#note-#{a.id} [data-thread-line]")
      refute has_element?(lv, "#note-#{a1.id} [data-replying-to]")
      refute has_element?(lv, "#note-#{a.id} [data-replying-to]")
      assert has_element?(lv, "#note-#{a2.id} [data-replying-to]", "@alice@remote.example.com")
    end

    test "marks replies by the entry's author with an Author badge", %{
      conn: conn,
      token: token
    } do
      author = person_fixture()
      checkin = checkin_fixture(%{place_uri: place_fixture().uri, author_uri: author.uri})
      by_author = comment_fixture(People.Scope.for_person(author), checkin)
      by_other = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#note-#{by_author.id} [data-author-badge]", "Author")
      refute has_element?(lv, "#note-#{by_other.id} [data-author-badge]")
    end

    test "marks the viewer's own replies", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin)
      theirs = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#note-#{mine.id}[data-own='true'].bg-accent\\/5")
      assert has_element?(lv, "#note-#{theirs.id}[data-own='false']")
      refute has_element?(lv, "#note-#{theirs.id}.bg-accent\\/5")
    end

    test "links each reply's time to its own page", %{conn: conn, checkin: checkin, token: token} do
      local = comment_fixture(person_scope_fixture(), checkin)
      remote = remote_note(checkin, "r-link", checkin.uri)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#note-#{local.id} a[data-note-link][href='/notes/#{local.id}']")
      assert has_element?(lv, "#note-#{remote.id} a[data-note-link][href='/notes/#{remote.id}']")
    end

    test "counts direct replies on each row", %{conn: conn, checkin: checkin, token: token} do
      parent = comment_fixture(person_scope_fixture(), checkin)
      reply_fixture(person_scope_fixture(), parent)
      reply_fixture(person_scope_fixture(), parent)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert lv |> element("#reply-to-#{parent.id}") |> render() =~ "2"
    end

    test "shows a deleted reply as a placeholder that keeps its place", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      gone = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Gone text"})
      kid = reply_fixture(person_scope_fixture(), gone, %{"content" => "Still here"})
      {:ok, _} = Entries.tombstone_entry(gone)

      {:ok, lv, html} = mount_conversation(conn, checkin, token)

      refute html =~ "Gone text"
      assert has_element?(lv, "#note-#{gone.id}[data-tombstoned]", "This reply was deleted.")
      assert dom_ids(lv, "#conversation-replies > li") == ["note-#{gone.id}", "note-#{kid.id}"]
    end
  end

  # ── Signed in, note in focus ───────────────────────────────────────────────

  describe "signed in, note in focus" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    test "names the entry, then the replies leading to the note, the note, and its replies", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      first = comment_fixture(person_scope_fixture(), checkin, %{"content" => "First"})
      focus = reply_fixture(person_scope_fixture(), first, %{"content" => "Focused"})
      under = reply_fixture(person_scope_fixture(), focus, %{"content" => "Under it"})
      sibling = reply_fixture(person_scope_fixture(), first, %{"content" => "A sibling"})

      {:ok, lv, html} = mount_conversation(conn, focus, token)

      place = Revix.Repo.preload(checkin, :place).place
      assert has_element?(lv, "#conversation-root[href='#{checkin.url}']", place.name)
      assert has_element?(lv, "#conversation-ancestors #note-#{first.id}", "First")
      assert has_element?(lv, "article#note-#{focus.id}[data-focused-note]", "Focused")
      assert dom_ids(lv, "#conversation-replies > li") == ["note-#{under.id}"]
      refute has_element?(lv, "#note-#{under.id} [data-replying-to]")
      refute html =~ "A sibling"
      refute has_element?(lv, "#note-#{sibling.id}")
    end

    test "shows a note filed outside the entry's thread, with its author", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      parent = remote_note(checkin, "stray-parent", checkin.uri, %{context: nil})
      focus = remote_note(checkin, "stray", parent.uri, %{context: nil})

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      assert has_element?(
               lv,
               "article#note-#{focus.id}[data-focused-note]",
               "@alice@remote.example.com"
             )
    end

    test "lists the replies under a note filed outside the entry's thread", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      parent = remote_note(checkin, "stray-top", checkin.uri, %{context: nil})
      focus = remote_note(checkin, "stray-mid", parent.uri, %{context: nil})
      child = remote_note(checkin, "stray-low", focus.uri, %{context: nil})

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      assert dom_ids(lv, "#conversation-replies > li") == ["note-#{child.id}"]
    end

    test "replies to a note filed outside the entry's thread", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      parent = remote_note(checkin, "stray-p", checkin.uri, %{context: nil})
      focus = remote_note(checkin, "stray-f", parent.uri, %{context: nil})

      {:ok, lv, _html} = mount_conversation(conn, focus, token)
      open_reply(lv, focus)
      assert has_element?(lv, "#composer-parent blockquote", "stray-f")

      submit_composer(lv, "Answering the stray")

      reply =
        Enum.find(
          Entries.Conversations.get_conversation(checkin),
          &(&1.content == "Answering the stray")
        )

      assert reply.in_reply_to_uri == focus.uri
      assert has_element?(lv, "#conversation-replies #note-#{reply.id}", "Answering the stray")
    end

    test "edits your own note filed outside the entry's thread", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      parent = remote_note(checkin, "stray-q", checkin.uri, %{context: nil})

      uri_fn = &"https://example.com/notes/#{&1}"

      {:ok, mine} =
        Entries.Notes.create_reply(
          scope,
          parent,
          %{"content" => "Mine", "published_tz" => "UTC"},
          uri_fn,
          uri_fn,
          context: nil
        )

      {:ok, lv, _html} = mount_conversation(conn, mine, token)
      open_editor(lv, mine)
      assert has_element?(lv, "#composer-title", "Edit reply")

      submit_composer(lv, "Mine, edited")

      assert has_element?(lv, "article#note-#{mine.id}", "Mine, edited")
    end

    test "deleting your own note filed outside the entry's thread shows it deleted", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      parent = remote_note(checkin, "stray-d", checkin.uri, %{context: nil})
      uri_fn = &"https://example.com/notes/#{&1}"

      {:ok, mine} =
        Entries.Notes.create_reply(
          scope,
          parent,
          %{"content" => "Delete me", "published_tz" => "UTC"},
          uri_fn,
          uri_fn,
          context: nil
        )

      {:ok, lv, _html} = mount_conversation(conn, parent, token)
      lv |> element("#delete-note-#{mine.id}") |> render_click()
      render(lv)

      assert has_element?(lv, "#note-#{mine.id}[data-tombstoned]")
    end

    test "says there are no replies yet under a note without any", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      focus = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      refute has_element?(lv, "#conversation-ancestors")
      assert has_element?(lv, "#conversation-end", "No replies yet")
    end

    test "names a post's title in the header", %{conn: conn, token: token} do
      post = post_fixture(%{name: "Trip report"})
      focus = comment_fixture(person_scope_fixture(), post)

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      assert has_element?(lv, "#conversation-root", "posted")
      assert has_element?(lv, "#conversation-root", "Trip report")
    end

    test "shows up to two earlier replies in full", %{conn: conn, checkin: checkin, token: token} do
      one = comment_fixture(person_scope_fixture(), checkin)
      two = reply_fixture(person_scope_fixture(), one)
      focus = reply_fixture(person_scope_fixture(), two)

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      refute has_element?(lv, "#show-earlier-replies")
      refute has_element?(lv, "#earlier-replies.hidden")
      assert has_element?(lv, "#earlier-replies #note-#{one.id}")
      assert has_element?(lv, "#conversation-ancestors #note-#{two.id}")
    end

    test "folds all but the direct parent when there are more than two", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      one = comment_fixture(person_scope_fixture(), checkin)
      two = reply_fixture(person_scope_fixture(), one)
      three = reply_fixture(person_scope_fixture(), two)
      focus = reply_fixture(person_scope_fixture(), three)

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      assert has_element?(lv, "#show-earlier-replies", "Show 2 earlier replies")
      assert has_element?(lv, "#earlier-replies.hidden #note-#{one.id}")
      assert has_element?(lv, "#earlier-replies.hidden #note-#{two.id}")
      refute has_element?(lv, "#earlier-replies #note-#{three.id}")
      assert has_element?(lv, "#conversation-ancestors #note-#{three.id}")
    end

    test "links a remote note in focus to its original", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      focus = remote_note(checkin, "far-away", checkin.uri)

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      assert has_element?(
               lv,
               "article#note-#{focus.id} a[data-original-link][href='#{focus.url}']"
             )
    end

    test "has no original link for a local note", %{conn: conn, checkin: checkin, token: token} do
      focus = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      refute has_element?(lv, "[data-original-link]")
    end

    test "a reply written here joins the entry's thread and shows under the note", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      focus = remote_note(checkin, "foreign-ctx", checkin.uri, %{context: "https://x/ctx"})

      {:ok, lv, _html} = mount_conversation(conn, focus, token)
      open_reply(lv, focus)
      html = submit_composer(lv, "Answer from the note page")

      assert html =~ "Answer from the note page"

      assert [reply] =
               Enum.filter(
                 Entries.Conversations.get_conversation(checkin),
                 &(&1.in_reply_to_uri == focus.uri)
               )

      assert reply.context == checkin.context
    end

    test "shows a deleted note in focus as a placeholder", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      focus = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Was here"})
      {:ok, _} = Entries.tombstone_entry(focus)

      {:ok, lv, html} = mount_conversation(conn, focus, token)

      refute html =~ "Was here"
      assert has_element?(lv, "article#note-#{focus.id}", "This reply was deleted.")
    end
  end

  # ── The reply dialog ───────────────────────────────────────────────────────

  describe "reply dialog" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    test "is closed until Reply is clicked", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      refute has_element?(lv, "#composer")
    end

    test "replying to the entry quotes the entry and returns focus to its button", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      assert has_element?(lv, "dialog#composer[phx-hook='ReplyDialog']")
      assert has_element?(lv, "#composer[data-return-focus='reply-to-entry']")
      assert has_element?(lv, "#composer-title", "Reply")
      assert has_element?(lv, "#composer-parent", "checked in at")
      assert has_element?(lv, "#composer-content[aria-label='Reply'][data-dialog-initial-focus]")
      assert has_element?(lv, "#composer-close[data-dialog-close]")
    end

    test "won't post under a reply deleted while the dialog was open", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      parent = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Soon gone"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, parent)
      {:ok, _} = Entries.tombstone_entry(parent)
      send(lv.pid, {:note_tombstoned, parent.id})
      submit_composer(lv, "Too late")

      assert has_element?(lv, "#composer-error", "no longer available")

      refute Enum.any?(
               Entries.Conversations.get_conversation(checkin),
               &(&1.content == "Too late")
             )
    end

    test "replying to a note quotes the note", %{conn: conn, checkin: checkin, token: token} do
      parent = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Quote me"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, parent)

      assert has_element?(lv, "#composer-parent blockquote", "Quote me")
      assert has_element?(lv, "#composer[data-return-focus='reply-to-#{parent.id}']")
    end

    test "posts a reply to the entry, closes, and focuses the new reply", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      html = submit_composer(lv, "My new reply")

      assert html =~ "My new reply"
      refute has_element?(lv, "#composer")
      assert [note] = Entries.Conversations.get_conversation(checkin)
      assert note.in_reply_to_uri == checkin.uri
      assert note.context == checkin.context
      id = "note-#{note.id}"
      assert_push_event(lv, "focus-element", %{id: ^id})
    end

    test "posts a reply to a note in the entry's thread", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      parent = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, parent)
      submit_composer(lv, "Nested")

      assert [reply] =
               Enum.filter(
                 Entries.Conversations.get_conversation(checkin),
                 &(&1.in_reply_to_uri == parent.uri)
               )

      assert reply.context == checkin.context
      assert has_element?(lv, "#note-#{reply.id}", "Nested")
    end

    for {label, link} <- [
          {"whose context is the entry's URI", :context},
          {"that replies to the entry directly", :in_reply_to}
        ] do
      test "can reply to a shown note #{label}", %{conn: conn, checkin: checkin, token: token} do
        attrs =
          case unquote(link) do
            :context -> %{context: checkin.uri, in_reply_to_uri: nil}
            :in_reply_to -> %{context: "https://remote.example.com/threads/1"}
          end

        parent = remote_note(checkin, "shown-#{unquote(link)}", checkin.uri, attrs)

        {:ok, lv, _html} = mount_conversation(conn, checkin, token)
        assert render(lv) =~ "shown-#{unquote(link)}"

        open_reply(lv, parent)
        submit_composer(lv, "Answer")

        assert Enum.any?(
                 Entries.Conversations.get_conversation(checkin),
                 &(&1.in_reply_to_uri == parent.uri)
               )
      end
    end

    test "won't open for a note from another thread", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      other_checkin = checkin_fixture(%{place_uri: place_fixture().uri})

      foreign =
        comment_fixture(person_scope_fixture(), other_checkin, %{"content" => "Elsewhere"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_click(lv, "open_composer", %{"parent_uri" => foreign.uri})
      render_submit(lv, "save", %{"content" => "Hijack"})

      refute has_element?(lv, "#composer")
      assert [%{uri: uri}] = Entries.Conversations.get_conversation(other_checkin)
      assert uri == foreign.uri
    end

    test "won't open for a deleted note", %{conn: conn, checkin: checkin, token: token} do
      gone = comment_fixture(person_scope_fixture(), checkin)
      {:ok, _} = Entries.tombstone_entry(gone)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_click(lv, "open_composer", %{"parent_uri" => gone.uri})

      refute has_element?(lv, "#composer")
    end

    test "a save with no dialog open does nothing", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_submit(lv, "save", %{"content" => "Out of nowhere"})

      assert Entries.Conversations.get_conversation(checkin) == []
    end

    test "Reply stays disabled until there is text", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      assert has_element?(lv, "#composer-submit[disabled]")
      lv |> form("#composer-form", %{content: "hi"}) |> render_change()
      refute has_element?(lv, "#composer-submit[disabled]")
      lv |> form("#composer-form", %{content: "   "}) |> render_change()
      assert has_element?(lv, "#composer-submit[disabled]")
    end

    test "a blank reply creates nothing", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      render_submit(lv, "save", %{"content" => ""})

      assert Entries.Conversations.get_conversation(checkin) == []
      assert has_element?(lv, "#composer-error")
      refute_push_event(lv, "focus-element", %{id: _})
    end

    test "counts down the characters left", %{conn: conn, checkin: checkin, token: token} do
      max = Entries.Notes.note_max_length(nil)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      assert has_element?(lv, "#composer-remaining", "#{max}")

      lv |> form("#composer-form", %{content: "four"}) |> render_change()
      assert has_element?(lv, "#composer-remaining", "#{max - 4}")
      assert has_element?(lv, "#composer-content[maxlength='#{max}']")
    end

    test "has no counter for an owner, who has no limit", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      refute has_element?(lv, "#composer-remaining")
      refute has_element?(lv, "#composer-content[maxlength]")
    end

    test "a reply that's too long says so in the dialog", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      too_long = String.duplicate("x", Entries.Notes.note_max_length(nil) + 1)

      render_submit(lv, "save", %{"content" => too_long})

      assert lv |> element("#composer-error[role=alert]") |> render() =~ "at most"
      assert has_element?(lv, "#composer")
      assert Entries.Conversations.get_conversation(checkin) == []
    end

    test "closing clears the error", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      lv |> form("#composer-form", %{content: "half-written"}) |> render_change()
      render_submit(lv, "save", %{"content" => ""})

      lv |> element("#composer-close") |> render_click()
      refute has_element?(lv, "#composer")

      reopened = open_reply(lv, checkin)
      refute reopened =~ "half-written"
      refute has_element?(lv, "#composer-error")
    end

    test "the text typed survives a validate", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      html = render_change(lv, "validate", %{"content" => "Typed before file selection"})

      assert html =~ "Typed before file selection"
    end
  end

  # A dropped socket (the phone backgrounds the page) remounts the LiveView.
  # LiveView then replays #composer-form only if the new render has a form
  # with that id and the same phx-change, sending its phx-auto-recover event.
  describe "recovering the dialog after a reconnect" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    defp recover(lv, params), do: render_hook(lv, "recover_composer", params)

    test "keeps a hidden form for recovery while the dialog is closed", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(
               lv,
               "form#composer-form[hidden][phx-change='validate'][phx-auto-recover='recover_composer']"
             )

      refute has_element?(lv, "#composer")
    end

    # A session can end while the page is in the background; the remounted,
    # signed-out view still recovers the form, to say why the text is gone.
    test "keeps the recovery form for a signed-out viewer", %{conn: conn, checkin: checkin} do
      {:ok, lv, _html} = mount_conversation(conn, checkin)
      assert has_element?(lv, "form#composer-form[hidden][phx-auto-recover='recover_composer']")
    end

    test "names the reply's target in the open form", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      refute has_element?(lv, "#composer-form[hidden]")
      assert has_element?(lv, "#composer-form[phx-auto-recover='recover_composer']")

      assert has_element?(
               lv,
               "#composer-form input[type=hidden][name=composer_mode][value=reply]"
             )

      assert has_element?(
               lv,
               "#composer-form input[type=hidden][name=composer_target][value='#{checkin.uri}']"
             )

      assert has_element?(
               lv,
               "#composer-form input[type=hidden][name=composer_trigger][value='reply-to-entry']"
             )
    end

    test "names the edited reply in the open form", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Editable"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)

      assert has_element?(lv, "#composer-form input[name=composer_mode][value=edit]")
      assert has_element?(lv, "#composer-form input[name=composer_target][value='#{mine.id}']")
    end

    test "reopens a reply with its text", %{conn: conn, checkin: checkin, token: token} do
      parent = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Quote me"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => parent.uri,
        "composer_trigger" => "reply-to-#{parent.id}",
        "content" => "Half-written answer"
      })

      assert has_element?(lv, "#composer-title", "Reply")
      assert has_element?(lv, "#composer-parent blockquote", "Quote me")
      assert has_element?(lv, "#composer[data-return-focus='reply-to-#{parent.id}']")
      assert has_element?(lv, "#composer-content", "Half-written answer")
    end

    test "reopens an edit with its text", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Original"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "edit",
        "composer_target" => mine.id,
        "composer_trigger" => "edit-note-#{mine.id}",
        "content" => "Original, half-edited"
      })

      assert has_element?(lv, "#composer-title", "Edit reply")
      assert has_element?(lv, "#composer[data-return-focus='edit-note-#{mine.id}']")
      assert has_element?(lv, "#composer-content", "Original, half-edited")
    end

    test "says when photos being added were dropped", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => checkin.uri,
        "composer_photos_dropped" => "true",
        "content" => "With photos"
      })

      assert has_element?(lv, "#composer-photos-dropped")
    end

    test "names dropped photos and photos marked for removal in the form", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin)
      image = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: mine.id, image_id: image.id})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)

      assert has_element?(lv, "#composer-form input[name=composer_photos_dropped][value=false]")
      refute has_element?(lv, "#composer-form input[name='composer_removed[]']")

      render_click(lv, "toggle_image_removal", %{"image-id" => image.id})

      assert has_element?(
               lv,
               "#composer-form input[type=hidden][name='composer_removed[]'][value='#{image.id}']"
             )
    end

    test "keeps the edit's photos marked for removal", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Two photos"})
      kept = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      removed = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})

      for {image, position} <- [{kept, 0}, {removed, 1}] do
        Revix.MediaFixtures.entry_image_fixture(%{
          entry_id: mine.id,
          image_id: image.id,
          position: position
        })
      end

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "edit",
        "composer_target" => mine.id,
        "composer_removed" => [removed.id, "not-on-this-reply"],
        "content" => "One photo"
      })

      assert has_element?(lv, "#edit-image-#{removed.id}[data-removed=true]")
      assert has_element?(lv, "#edit-image-#{kept.id}[data-removed=false]")
      refute has_element?(lv, "#composer-photos-dropped")
      lv |> form("#composer-form", %{content: "One photo"}) |> render_submit()

      assert [%{image_id: id}] = Revix.Repo.all(Revix.Media.EntryImage)
      assert id == kept.id
    end

    test "names photos being added, and photos already dropped, in the form", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn, :owner)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      dropped = "#composer-form input[name=composer_photos_dropped][value=true]"

      open_reply(lv, checkin)
      type_draft(lv, "With a photo")
      upload_photo(lv)
      assert has_element?(lv, dropped)

      close_dialog(lv)
      open_reply(lv, checkin)
      refute has_element?(lv, "#composer-form [id^='upload-entry-']")
      assert has_element?(lv, dropped)
    end

    test "keeps an edit's photos when none were marked", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "One photo"})
      image = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: mine.id, image_id: image.id})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "edit",
        "composer_target" => mine.id,
        "content" => "Edited"
      })

      assert has_element?(lv, "#edit-image-#{image.id}[data-removed=false]")
    end

    test "reopens a reply unlike what was already sent", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment_fixture(scope, checkin, %{"content" => "Earlier words"})
      deleted = comment_fixture(scope, checkin, %{"content" => "Deleted words"})
      {:ok, _} = Entries.tombstone_entry(deleted)

      photo_only = comment_fixture(scope, checkin)
      photo_only |> Ecto.Changeset.change(content: nil) |> Revix.Repo.update!()

      for text <- ["New words", "Deleted words"] do
        {:ok, lv, _html} = mount_conversation(conn, checkin, token)

        recover(lv, %{
          "composer_mode" => "reply",
          "composer_target" => checkin.uri,
          "content" => text
        })

        assert has_element?(lv, "#composer-content", text)
      end
    end

    # The socket can drop after a save lands but before its reply does.
    test "ignores a reply already sent", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment_fixture(scope, checkin, %{"content" => "Already sent"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => checkin.uri,
        "content" => " Already sent\n"
      })

      refute has_element?(lv, "#composer")
    end

    test "reopens a reply someone else already sent", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment_fixture(person_scope_fixture(), checkin, %{"content" => "Same words"})
      parent = comment_fixture(person_scope_fixture(), checkin)
      comment_fixture(scope, parent, %{"content" => "Same words"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => checkin.uri,
        "content" => "Same words"
      })

      assert has_element?(lv, "#composer-content", "Same words")
    end

    test "ignores an edit already saved", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Saved edit"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "edit",
        "composer_target" => mine.id,
        "content" => "Saved edit"
      })

      refute has_element?(lv, "#composer")
    end

    test "ignores text that isn't a string", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => checkin.uri,
        "content" => %{"not" => "text"}
      })

      assert Process.alive?(lv.pid)
      refute has_element?(lv, "#composer")
    end

    test "ignores blank text", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => checkin.uri,
        "content" => "  \n "
      })

      refute has_element?(lv, "#composer")
    end

    test "ignores a form with no text", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      recover(lv, %{"composer_mode" => "reply", "composer_target" => checkin.uri})
      refute has_element?(lv, "#composer")
    end

    test "ignores a parent outside the conversation", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => "https://elsewhere.example/notes/1",
        "content" => "Lost"
      })

      refute has_element?(lv, "#composer")
    end

    test "ignores someone else's reply and a deleted one", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      theirs = comment_fixture(person_scope_fixture(), checkin)
      gone = comment_fixture(scope, checkin)
      {:ok, _} = Entries.tombstone_entry(gone)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      for note <- [theirs, gone] do
        recover(lv, %{"composer_mode" => "edit", "composer_target" => note.id, "content" => "x"})
        refute has_element?(lv, "#composer")
      end
    end

    test "ignores an unknown mode", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      recover(lv, %{
        "composer_mode" => "other",
        "composer_target" => checkin.uri,
        "content" => "x"
      })

      refute has_element?(lv, "#composer")
    end

    # Signed out, a note in focus shows nothing, but the text still went.
    test "says why on a note's page for a signed-out viewer", %{conn: conn, checkin: checkin} do
      note = comment_fixture(person_scope_fixture(), checkin)
      {:ok, lv, _html} = mount_conversation(conn, note)
      refute has_element?(lv, "#conversation-notice")

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => note.uri,
        "content" => "Lost text"
      })

      assert has_element?(lv, "#conversation-notice", "You must sign in to do that.")
      refute has_element?(lv, "#conversation")
    end

    test "is refused for a signed-out viewer", %{conn: conn, checkin: checkin} do
      {:ok, lv, _html} = mount_conversation(conn, checkin)

      recover(lv, %{
        "composer_mode" => "reply",
        "composer_target" => checkin.uri,
        "content" => "Sneaky"
      })

      assert Process.alive?(lv.pid)
      refute has_element?(lv, "#composer")
      assert has_element?(lv, "#conversation-notice", "You must sign in to do that.")
    end
  end

  describe "events from a signed-out viewer" do
    test "are refused without crashing", %{conn: conn, checkin: checkin} do
      comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Top"})
      {:ok, lv, _html} = mount_conversation(conn, checkin)

      render_hook(lv, "open_composer", %{"parent_uri" => checkin.uri})
      render_hook(lv, "save", %{"content" => "Sneaky"})
      render_hook(lv, "like_note", %{"uri" => comment.uri})
      render_hook(lv, "unlike_note", %{"uri" => comment.uri})
      render_hook(lv, "edit_note", %{"note_id" => comment.id})
      render_hook(lv, "delete_note", %{"note_id" => comment.id})

      assert Process.alive?(lv.pid)
      refute has_element?(lv, "#composer")
      assert [%{uri: uri, tombstoned_at: nil}] = Entries.Conversations.get_conversation(checkin)
      assert uri == comment.uri
      assert Likes.get_active_likes_for_entry(comment.uri) == []
    end
  end

  # ── Likes ──────────────────────────────────────────────────────────────────

  describe "like_note / unlike_note" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope, comment_scope: person_scope_fixture()}
    end

    test "like adds a like and shows the count", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      lv |> element("#like-#{comment.id}") |> render_click()
      render(lv)

      assert Likes.count_active_likes(comment.uri) == 1
      assert has_element?(lv, "#like-#{comment.id}[aria-pressed='true'] [data-like-count]", "1")
    end

    test "unlike removes it", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin)
      {:ok, _} = Likes.like_entry(scope, comment.uri, "UTC", checkin.context)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      lv |> element("#like-#{comment.id}[phx-click='unlike_note']") |> render_click()
      render(lv)

      assert Likes.count_active_likes(comment.uri) == 0
      assert has_element?(lv, "#like-#{comment.id}[aria-pressed='false']")
    end

    test "is disabled on your own reply", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      assert has_element?(lv, "#like-#{mine.id}[disabled]")
    end

    test "a like takes the browser zone", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin)
      conn = put_connect_params(conn, %{"timezone" => "Asia/Tokyo"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_hook(lv, "like_note", %{"uri" => comment.uri})
      render(lv)

      assert [%{published_tz: "Asia/Tokyo"}] = Likes.get_active_likes_for_entry(comment.uri)
    end
  end

  # ── Editing ────────────────────────────────────────────────────────────────

  describe "editing in the dialog" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    test "opens with the reply's text and returns focus to its Edit button", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Editable"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)

      assert has_element?(lv, "#composer-title", "Edit reply")
      assert has_element?(lv, "#composer[data-return-focus='edit-note-#{mine.id}']")
      assert has_element?(lv, "#composer-content[aria-label='Edit reply']", "Editable")
      assert has_element?(lv, "#composer-submit", "Save")
      refute has_element?(lv, "#composer-submit[disabled]")
      refute has_element?(lv, "#composer-parent")
    end

    test "saves the new text, closes, and focuses the reply", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)
      html = submit_composer(lv, "Updated")

      assert html =~ "Updated"
      refute html =~ "Original"
      refute has_element?(lv, "#composer")
      id = "note-#{mine.id}"
      assert_push_event(lv, "focus-element", %{id: ^id})
    end

    test "offers no Edit or Delete on someone else's reply", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      theirs = comment_fixture(person_scope_fixture(), checkin)
      remote = remote_note(checkin, "r-noedit", checkin.uri)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      for note <- [theirs, remote] do
        assert has_element?(lv, "#note-#{note.id}")
        refute has_element?(lv, "#edit-note-#{note.id}")
        refute has_element?(lv, "#delete-note-#{note.id}")
      end
    end

    test "won't open for someone else's reply or a deleted one", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      theirs = comment_fixture(person_scope_fixture(), checkin)
      gone = comment_fixture(scope, checkin)
      {:ok, _} = Entries.tombstone_entry(gone)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_click(lv, "edit_note", %{"note_id" => theirs.id})
      refute has_element?(lv, "#composer")
      render_click(lv, "edit_note", %{"note_id" => gone.id})
      refute has_element?(lv, "#composer")
    end

    test "an edit that's too long says so and leaves the reply unchanged", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)
      too_long = String.duplicate("x", Entries.Notes.note_max_length(scope) + 1)
      render_submit(lv, "save", %{"content" => too_long})

      assert render(lv) =~ "Couldn&#39;t save your edit. Content should be at most"
      assert {:ok, %{content: "Original"}} = Entries.Notes.get_note(mine.id)
    end

    test "saving a reply deleted while the dialog was open says so", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)
      {:ok, _} = Entries.tombstone_entry(mine)
      render_submit(lv, "save", %{"content" => "Sneaky"})

      assert render(lv) =~ "This reply has been deleted."
      assert {:ok, %{content: "Original"}} = Entries.Notes.get_note(mine.id)
    end

    test "saving a reply that disappeared says so", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)
      Revix.Repo.delete!(mine)

      assert submit_composer(lv, "Too late") =~ "That reply is no longer available."
    end
  end

  describe "deleting" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    test "tombstones the reply and shows a placeholder", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "To delete"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#delete-note-#{mine.id}[data-confirm='Delete this reply?']")
      lv |> element("#delete-note-#{mine.id}") |> render_click()

      html = render(lv)
      refute html =~ "To delete"
      assert has_element?(lv, "#note-#{mine.id}[data-tombstoned]")
      assert {:ok, %{tombstoned_at: %DateTime{}}} = Entries.Notes.get_note(mine.id)
    end

    test "a forged delete of someone else's reply does nothing", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      theirs = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_click(lv, "delete_note", %{"note_id" => theirs.id})

      assert {:ok, %{tombstoned_at: nil}} = Entries.Notes.get_note(theirs.id)
    end

    test "a delete of a missing reply does nothing", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_click(lv, "delete_note", %{"note_id" => "nonexistent"})
      assert Process.alive?(lv.pid)
    end
  end

  # ── Real-time updates ──────────────────────────────────────────────────────

  describe "real-time updates" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    test "a new reply shows up", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Live update"})
      send(lv.pid, {:note_created, comment})

      assert render(lv) =~ "Live update"
    end

    test "a new remote reply shows up", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      note = remote_note(checkin, "live-remote", checkin.uri)
      send(lv.pid, {:note_created, note})

      assert render(lv) =~ "live-remote"
    end

    test "a hard delete refreshes the list", %{conn: conn, checkin: checkin, token: token} do
      comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Going away"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      Revix.Repo.delete!(comment)
      send(lv.pid, {:note_deleted, comment.id})

      refute render(lv) =~ "Going away"
    end

    test "a like elsewhere refreshes the counts", %{conn: conn, checkin: checkin, token: token} do
      comment = comment_fixture(person_scope_fixture(), checkin)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      {:ok, _} = Likes.like_entry(person_scope_fixture(), comment.uri, "UTC", checkin.context)
      send(lv.pid, {:entry_liked, comment.uri, "someone"})

      assert has_element?(lv, "#like-#{comment.id} [data-like-count]", "1")
    end
  end

  # ── Remote replies ─────────────────────────────────────────────────────────

  describe "a fetched entry" do
    test "shows the notice until someone here engages", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn)

      fetched =
        checkin
        |> remote_note("fetched-root", nil, %{context: nil})
        |> Ecto.Changeset.change(fetched_at: ~U[2026-12-01 12:00:00Z])
        |> Revix.Repo.update!()

      {:ok, lv, _html} = mount_conversation(conn, fetched, token)

      assert has_element?(lv, "#note-#{fetched.id} #fetched-notice")

      lv |> element("#like-#{fetched.id}") |> render_click()
      refute has_element?(lv, "#fetched-notice")

      lv |> element("#like-#{fetched.id}") |> render_click()
      assert has_element?(lv, "#fetched-notice")

      open_reply(lv, fetched)
      submit_composer(lv, "Keep this conversation")
      refute has_element?(lv, "#fetched-notice")
    end

    test "says nothing on a delivered entry", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn)
      delivered = remote_note(checkin, "delivered-root", nil, %{context: nil})

      {:ok, lv, _html} = mount_conversation(conn, delivered, token)

      refute has_element?(lv, "#fetched-notice")
    end
  end

  describe "a remote root with no context" do
    setup %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn)
      root = remote_note(checkin, "no-ctx-root", nil, %{context: nil})
      %{conn: conn, token: token, scope: scope, root: root}
    end

    test "can be liked", %{conn: conn, token: token, root: root} do
      {:ok, lv, _html} = mount_conversation(conn, root, token)

      lv |> element("#like-#{root.id}") |> render_click()
      render(lv)

      assert Likes.count_active_likes(root.uri) == 1
    end

    test "files a reply written on its page under the root", %{
      conn: conn,
      token: token,
      root: root
    } do
      {:ok, lv, _html} = mount_conversation(conn, root, token)

      open_reply(lv, root)
      submit_composer(lv, "Filed under the root")

      assert [reply] = Entries.Conversations.get_conversation(root)
      assert reply.context == root.uri
    end

    test "shows a reply posted elsewhere as it arrives", %{conn: conn, token: token, root: root} do
      {:ok, lv, _html} = mount_conversation(conn, root, token)

      reply = comment_fixture(person_scope_fixture(), root, %{"content" => "From afar"})

      assert reply.context == root.uri
      assert render(lv) =~ "From afar"
    end

    test "doesn't hear events from another context-less root", %{
      conn: conn,
      token: token,
      root: root,
      checkin: checkin
    } do
      other = remote_note(checkin, "no-ctx-other", nil, %{context: nil})
      {:ok, lv, _html} = mount_conversation(conn, root, token)

      comment_fixture(person_scope_fixture(), other, %{"content" => "Elsewhere"})

      refute render(lv) =~ "Elsewhere"
    end
  end

  describe "remote replies" do
    setup %{conn: conn} do
      {conn, token, _scope} = sign_in(conn)
      %{conn: conn, token: token}
    end

    test "shows a fallback handle for a remote author with no local person", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote_note(checkin, "r2", checkin.uri)

      {:ok, _lv, html} = mount_conversation(conn, checkin, token)
      assert html =~ "@alice@remote.example.com"
    end

    test "shows replies linked by nil or foreign context", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote_note(checkin, "nil-ctx", checkin.uri, %{context: nil})
      remote_note(checkin, "foreign-ctx", checkin.uri, %{context: "https://x/contexts/abc"})

      {:ok, _lv, html} = mount_conversation(conn, checkin, token)
      assert html =~ "nil-ctx"
      assert html =~ "foreign-ctx"
    end

    test "names a remote parent further up", %{conn: conn, checkin: checkin, token: token} do
      parent = remote_note(checkin, "parent-1", checkin.uri)

      remote_note(checkin, "reply-1", parent.uri, %{
        author_uri: "https://remote.example.com/users/bob",
        published_at_utc: ~U[2024-01-01 11:00:00Z]
      })

      remote_note(checkin, "reply-2", parent.uri, %{
        author_uri: "https://remote.example.com/users/carol",
        published_at_utc: ~U[2024-01-01 12:00:00Z]
      })

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "[data-replying-to]", "@alice@remote.example.com")
    end
  end

  describe "blocking a remote author" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn, :owner)
      %{conn: conn, token: token, scope: scope}
    end

    defp open_block(lv, note), do: lv |> element("#block-author-#{note.id}") |> render_click()

    defp choose_block(lv, choice, purge) do
      lv |> form("#block-dialog-form", %{choice: choice, purge: purge}) |> render_change()
    end

    defp confirm_block(lv), do: lv |> element("#block-dialog-modal .btn-error") |> render_click()

    test "offers Block on remote replies only", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      local = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#block-author-#{remote.id}")
      refute has_element?(lv, "#block-author-#{local.id}")
    end

    test "is not offered to someone who isn't the owner", %{conn: conn, checkin: checkin} do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {conn, token, _scope} = sign_in(conn)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      refute has_element?(lv, "#block-author-#{remote.id}")
    end

    test "offers the author and each domain level", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)

      assert has_element?(lv, "#block-dialog-modal", "https://remote.example.com/users/alice")
      assert has_element?(lv, "#block-dialog-form input[value='user'][checked]")
      assert has_element?(lv, "#block-dialog-form input[value='domain:remote.example.com']")
      assert has_element?(lv, "#block-dialog-form input[value='domain:example.com']")
      refute has_element?(lv, "#block-dialog-form input[value='domain:com']")
    end

    test "blocks the author", %{conn: conn, checkin: checkin, token: token} do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)
      confirm_block(lv)

      assert [%{kind: :user, value: "https://remote.example.com/users/alice"}] =
               Revix.Blocks.list_blocks()

      refute has_element?(lv, "#block-dialog-modal")
      assert has_element?(lv, "#block-dialog-status", "Blocked")
      refute_enqueued(worker: Revix.Workers.PurgeBlockedWorker)
    end

    test "blocks a domain and queues a purge when asked", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)
      choose_block(lv, "domain:example.com", "true")
      confirm_block(lv)

      assert [%{kind: :domain, value: "example.com"} = block] = Revix.Blocks.list_blocks()
      assert_enqueued(worker: Revix.Workers.PurgeBlockedWorker, args: %{block_id: block.id})
      assert has_element?(lv, "#block-dialog-status", "deleted")
    end

    test "refuses a domain that wasn't offered", %{conn: conn, checkin: checkin, token: token} do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)

      lv
      |> with_target("#block-dialog")
      |> render_change("change", %{"choice" => "domain:other.test", "purge" => "false"})

      confirm_block(lv)

      assert Revix.Blocks.list_blocks() == []
      assert has_element?(lv, "#block-dialog-modal [role=alert]")
    end

    test "refuses an unrecognised choice", %{conn: conn, checkin: checkin, token: token} do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)

      lv
      |> with_target("#block-dialog")
      |> render_change("change", %{"choice" => "everything", "purge" => "false"})

      confirm_block(lv)

      assert Revix.Blocks.list_blocks() == []
      assert has_element?(lv, "#block-dialog-modal [role=alert]")
    end

    test "ignores an open event without a URI", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      lv |> with_target("#block-dialog") |> render_click("open", %{})

      refute has_element?(lv, "#block-dialog-modal")
      assert Process.alive?(lv.pid)
    end

    test "won't open for a URI that isn't a string", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      lv |> with_target("#block-dialog") |> render_click("open", %{"uri" => 42})

      refute has_element?(lv, "#block-dialog-modal")
    end

    test "treats a block that already exists as done", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)

      {:ok, _} =
        Revix.Blocks.create_block(%{
          "kind" => "user",
          "value" => "https://remote.example.com/users/alice"
        })

      confirm_block(lv)

      refute has_element?(lv, "#block-dialog-modal")
      assert has_element?(lv, "#block-dialog-status", "Already blocked")
      assert length(Revix.Blocks.list_blocks()) == 1
    end

    test "says which block already covers the author", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "example.com"})
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)

      assert has_element?(lv, "#block-dialog-existing", "example.com")
    end

    test "says nothing about an existing block when there is none", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)

      refute has_element?(lv, "#block-dialog-existing")
    end

    test "says plainly when deleting stored content is chosen", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)
      refute has_element?(lv, "#block-dialog-purge-warning")
      refute has_element?(lv, "#block-dialog-modal .btn-error", "delete")

      choose_block(lv, "user", "true")

      assert has_element?(lv, "#block-dialog-purge-warning", "can't be restored")
      assert has_element?(lv, "#block-dialog-modal .btn-error", "Block and delete content")
    end

    test "keeps an empty status region on the page for announcements", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#block-dialog-status[role=status]")
      refute has_element?(lv, "#block-dialog-status", "Blocked")
    end

    test "marks the author's replies as blocked once blocked", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      refute has_element?(lv, "#blocked-author-#{remote.id}")

      open_block(lv, remote)
      confirm_block(lv)

      assert has_element?(lv, "#blocked-author-#{remote.id}", "Blocked")
    end

    test "marks replies from an already-blocked author", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      remote = remote_note(checkin, "r-block", checkin.uri)
      local = comment_fixture(scope, checkin)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "example.com"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert has_element?(lv, "#blocked-author-#{remote.id}")
      refute has_element?(lv, "#blocked-author-#{local.id}")
    end

    test "doesn't show blocks to someone who isn't the owner", %{conn: conn, checkin: checkin} do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "example.com"})
      {conn, token, _scope} = sign_in(conn)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      refute has_element?(lv, "#blocked-author-#{remote.id}")
    end

    test "cancelling blocks nothing", %{conn: conn, checkin: checkin, token: token} do
      remote = remote_note(checkin, "r-block", checkin.uri)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      open_block(lv, remote)
      lv |> element("#block-dialog-modal [data-confirm-dialog-cancel]") |> render_click()

      refute has_element?(lv, "#block-dialog-modal")
      assert Revix.Blocks.list_blocks() == []
    end

    test "won't open for a local person", %{conn: conn, checkin: checkin, token: token} do
      local = person_fixture()
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      lv |> with_target("#block-dialog") |> render_click("open", %{"uri" => local.uri})

      refute has_element?(lv, "#block-dialog-modal")
    end

    test "won't open or block for someone who isn't the owner", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      lv
      |> with_target("#block-dialog")
      |> render_click("open", %{"uri" => "https://remote.example.com/users/alice"})

      refute has_element?(lv, "#block-dialog-modal")

      lv |> with_target("#block-dialog") |> render_click("confirm", %{})
      assert Revix.Blocks.list_blocks() == []
    end
  end

  # ── Images ─────────────────────────────────────────────────────────────────

  describe "image upload in the dialog" do
    test "a regular user gets no file input", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      refute has_element?(lv, "#composer input[type=file]")
    end

    test "a contributor gets a labelled file input on the form with phx-change", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn, :contributor)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      assert has_element?(lv, ~s(#composer-form[phx-change="validate"]))
      assert has_element?(lv, ~s(#composer-form input[type="file"][aria-label="Add photos"]))
    end

    test "a reply to a note can carry an image", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)
      parent = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, parent)
      upload_photo(lv)
      submit_composer(lv, "")

      assert [reply] =
               Enum.filter(
                 Entries.Conversations.get_conversation(checkin),
                 &(&1.in_reply_to_uri == parent.uri)
               )

      assert reply.content == nil
      assert length(reply.entry_images) == 1
    end

    test "enqueues the federated Create only after the image is attached", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      report_delivery_jobs_at_attach(lv)
      Entries.subscribe_to_context(checkin.context)

      open_reply(lv, checkin)
      upload_photo(lv)
      submit_composer(lv, "With a photo")

      assert_received {:delivery_jobs_at_attach, []}
      assert_received {:note_created, %{id: id}}

      assert [%{args: %{"activity_type" => "Create"}}] =
               all_enqueued(worker: Revix.Workers.DeliverEntryWorker, args: %{"entry_id" => id})
    end

    test "a staged image enables Reply", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      assert has_element?(lv, "#composer-submit[disabled]")

      upload_photo(lv)
      refute has_element?(lv, "#composer-submit[disabled]")
    end

    test "won't post while a photo is still uploading", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_file(lv, "slow.jpg", File.read!("test/support/fixtures/test.jpg"), 50)

      for content <- ["", "Some words"] do
        submit_composer(lv, content)

        assert has_element?(lv, "#composer-error", "still uploading")
        assert Entries.Conversations.get_conversation(checkin) == []
      end
    end

    test "waits for every photo, not just the first", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_photo(lv, "done.jpg")
      upload_file(lv, "slow.jpg", File.read!("test/support/fixtures/test.jpg"), 50)

      assert has_element?(lv, "#composer-submit[disabled]")
      submit_composer(lv, "")
      assert Entries.Conversations.get_conversation(checkin) == []
    end

    @tag :capture_log
    test "keeps a photo-only reply when one of its photos can be used", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_photo(lv, "good.jpg")
      upload_file(lv, "fake.jpg", "not really a picture")
      submit_composer(lv, "")

      assert [%{entry_images: [_]}] = Entries.Conversations.get_conversation(checkin)
    end

    test "says to wait while a photo is still uploading", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_file(lv, "slow.jpg", File.read!("test/support/fixtures/test.jpg"), 50)

      assert has_element?(lv, "#composer-submit[disabled]")
    end

    @tag :capture_log
    test "drops a reply whose only photo can't be used", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_file(lv, "fake.jpg", "not really a picture")
      submit_composer(lv, "")

      assert has_element?(lv, "#composer-error", "couldn't be used")
      assert Entries.Conversations.get_conversation(checkin) == []
      assert all_enqueued(worker: Revix.Workers.DeliverEntryWorker) == []
    end

    @tag :capture_log
    test "keeps a reply with words when its photo can't be used", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_file(lv, "fake.jpg", "not really a picture")
      submit_composer(lv, "Words stay")

      assert [%{content: "Words stay", entry_images: []}] =
               Entries.Conversations.get_conversation(checkin)
    end

    test "cancelling a pending upload drops it", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_photo(lv)
      assert has_element?(lv, "[id^='upload-entry-']")

      lv |> element("#composer-form button[phx-click='cancel_upload']") |> render_click()
      refute has_element?(lv, "[id^='upload-entry-']")
    end

    test "closing the dialog drops staged uploads", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_photo(lv)
      lv |> element("#composer-close") |> render_click()

      open_reply(lv, checkin)
      refute has_element?(lv, "[id^='upload-entry-']")
      assert Entries.Conversations.get_conversation(checkin) == []
    end

    test "a file type it doesn't accept says so", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :contributor)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      lv
      |> file_input("#composer-form", :images, [
        %{name: "notes.txt", content: "not a photo", type: "text/plain"}
      ])
      |> render_upload("notes.txt")

      assert render(lv) =~ "notes.txt: File type not accepted"
    end

    test "too many files at once says so", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :contributor)
      content = File.read!("test/support/fixtures/test.jpg")

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      photos =
        for n <- 1..5,
            do: %{
              name: "p#{n}.jpg",
              content: content,
              size: byte_size(content),
              type: "image/jpeg"
            }

      lv |> file_input("#composer-form", :images, photos) |> render_upload("p1.jpg")

      assert render(lv) =~ "Too many files (max 4)"
    end
  end

  describe "image display in a row" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    defp extract_note_img(html) do
      [_, after_marker] =
        String.split(html, ~s(class="rounded w-48 max-h-48 object-cover"), parts: 2)

      [img, _] = String.split(after_marker, ">", parts: 2)
      img
    end

    test "shows a photo the reply references inline, not with its other photos", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      inline = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri, alt: "In"})
      other = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri, alt: "Out"})

      comment =
        comment_fixture(scope, checkin, %{"content" => "Hi\n\n![x](attachment:#{inline.id})"})

      Revix.MediaFixtures.entry_image_fixture(%{entry_id: comment.id, image_id: inline.id})

      Revix.MediaFixtures.entry_image_fixture(%{
        entry_id: comment.id,
        image_id: other.id,
        position: 1
      })

      {:ok, lv, html} = mount_conversation(conn, checkin, token)

      refute html =~ "attachment:"
      assert has_element?(lv, ".note-content figure img[alt='In']")
      refute has_element?(lv, ".note-content + div img[alt='In']")
      assert has_element?(lv, ".note-content + div img[alt='Out']")
    end

    test "a quoted reply drops its inline photo markers", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      parent =
        comment_fixture(person_scope_fixture(), checkin, %{
          "content" => "Quote me\n\n![x](attachment:Ab3dEf5GhJk)"
        })

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, parent)

      refute lv |> element("#composer-parent blockquote") |> render() =~ "attachment:"
    end

    test "uses the :medium version with no size attributes before dimensions are captured", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin)
      image = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: comment.id, image_id: image.id})

      {:ok, _lv, html} = mount_conversation(conn, checkin, token)
      img = extract_note_img(html)

      assert html =~ "/uploads/images/#{image.id}"
      refute img =~ "width="
      refute img =~ "srcset="
    end

    test "renders real dimensions and srcset once captured", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin)

      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [image]} =
        Revix.Media.create_and_attach_images(comment.id, scope.person.uri, [upload])

      {:ok, _lv, html} = mount_conversation(conn, checkin, token)
      img = extract_note_img(html)

      assert img =~ ~s(width="800")
      assert img =~ ~s(height="400")
      assert img =~ "sizes=\"192px\""
      assert img =~ "uploads/images/#{image.id}/large.jpg"
      assert img =~ "1200w"
    end
  end

  describe "editing images in the dialog" do
    defp attach_image(entry, position \\ 0) do
      image = Revix.MediaFixtures.image_fixture(%{author_uri: entry.author_uri})

      Revix.MediaFixtures.entry_image_fixture(%{
        entry_id: entry.id,
        image_id: image.id,
        position: position
      })

      image
    end

    defp toggle_removal(lv, image) do
      lv
      |> element("button[phx-click='toggle_image_removal'][phx-value-image-id='#{image.id}']")
      |> render_click()
    end

    defp image_ids(entry), do: Enum.map(Revix.Media.get_images_for_entry(entry.id), & &1.id)

    test "won't save an edit while a photo is still uploading", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn, :owner)
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      upload_file(lv, "slow.jpg", File.read!("test/support/fixtures/test.jpg"), 50)
      submit_composer(lv, "Changed")

      assert has_element?(lv, "#composer-error", "still uploading")
      assert {:ok, %{content: "Original"}} = Entries.Notes.get_note(comment.id)
    end

    @tag :capture_log
    test "an edit that would leave the reply empty keeps it as it was", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn, :owner)
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      upload_file(lv, "fake.jpg", "not really a picture")
      submit_composer(lv, "")

      assert has_element?(lv, "#composer-error", "couldn't be used")
      assert {:ok, %{content: "Original"}} = Entries.Notes.get_note(comment.id)

      refute_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"activity_type" => "Update"}
      )
    end

    @tag :capture_log
    test "an edit can drop the words when a photo stays, even if a new one fails", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn, :owner)
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})
      kept = attach_image(comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      upload_file(lv, "fake.jpg", "not really a picture")
      submit_composer(lv, "")

      refute has_element?(lv, "#composer")
      assert {:ok, %{content: nil}} = Entries.Notes.get_note(comment.id)
      assert image_ids(comment) == [kept.id]
    end

    test "the author removes an image when saving, and the orphaned image is deleted", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn)
      comment = comment_fixture(scope, checkin, %{"content" => "Two photos"})
      kept = attach_image(comment, 0)
      removed = attach_image(comment, 1)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, removed)

      assert has_element?(lv, "#edit-image-#{removed.id}[data-removed='true'] button", "Undo")
      assert image_ids(comment) == [kept.id, removed.id]

      submit_composer(lv, "Two photos")

      assert image_ids(comment) == [kept.id]
      refute Revix.Repo.get(Revix.Media.Image, removed.id)
      refute has_element?(lv, "#composer")
      assert %DateTime{} = Revix.Repo.get!(Entries.Entry, comment.id).modified_at_utc
    end

    test "text typed survives toggling a removal, and closing keeps both", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn)
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})
      image = attach_image(comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      lv |> form("#composer-form", %{content: "Typed so far"}) |> render_change()
      toggle_removal(lv, image)

      assert lv |> element("#composer-content") |> render() =~ "Typed so far"

      lv |> element("#composer-close") |> render_click()
      open_editor(lv, comment)
      assert lv |> element("#composer-content") |> render() =~ "Typed so far"
      assert has_element?(lv, "#edit-image-#{image.id}[data-removed='true']")
    end

    test "undoing a removal keeps the image", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn)
      comment = comment_fixture(scope, checkin)
      image = attach_image(comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, image)
      toggle_removal(lv, image)

      assert has_element?(lv, "#edit-image-#{image.id}[data-removed='false'] button", "Remove")
      submit_composer(lv, "Still has a photo")
      assert image_ids(comment) == [image.id]
    end

    test "editing another reply keeps the first one's staged removals apart", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn)
      first = comment_fixture(scope, checkin, %{"content" => "First"})
      second = comment_fixture(scope, checkin, %{"content" => "Second"})
      image = attach_image(first)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, first)
      toggle_removal(lv, image)
      render_click(lv, "edit_note", %{"note_id" => second.id})
      refute has_element?(lv, "#edit-image-#{image.id}")
      submit_composer(lv, "Second, edited")
      assert image_ids(first) == [image.id]

      render_click(lv, "edit_note", %{"note_id" => first.id})
      assert has_element?(lv, "#edit-image-#{image.id}[data-removed='true'] button")
    end

    test "a regular user gets no file input in the editor", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn)
      comment = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)

      assert has_element?(lv, "#composer-form")
      refute has_element?(lv, "#composer-form input[type=file]")
    end

    test "a contributor adds an image after the existing ones", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn, :contributor)
      comment = comment_fixture(scope, checkin)
      existing = attach_image(comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      assert has_element?(lv, ~s(#composer-form input[type="file"][aria-label="Add photos"]))
      upload_photo(lv)
      submit_composer(lv, "Now with two")

      existing_id = existing.id
      assert [^existing_id, new_id] = image_ids(comment)
      assert new_id != existing_id
    end

    test "a new image lands after the kept ones even when an earlier one is removed", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn, :contributor)
      comment = comment_fixture(scope, checkin)
      removed = attach_image(comment, 0)
      kept = attach_image(comment, 1)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, removed)
      upload_photo(lv)
      submit_composer(lv, "Swapped the first photo")

      kept_id = kept.id
      assert [^kept_id, new_id] = image_ids(comment)
      assert new_id != removed.id
    end

    test "exactly four images in total is allowed", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn, :contributor)
      comment = comment_fixture(scope, checkin)
      for position <- 0..2, do: attach_image(comment, position)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      upload_photo(lv)
      html = submit_composer(lv, "Four photos")

      refute html =~ "at most 4 photos"
      assert length(image_ids(comment)) == 4
    end

    test "a reply with four images offers no file input until one is removed", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn, :contributor)
      comment = comment_fixture(scope, checkin)
      [first | _] = for position <- 0..3, do: attach_image(comment, position)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      refute has_element?(lv, "#composer-form input[type=file]")

      toggle_removal(lv, first)
      assert has_element?(lv, "#composer-form input[type=file]")
    end

    test "more than four images in total is refused and changes nothing", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn, :contributor)
      comment = comment_fixture(scope, checkin, %{"content" => "Three photos"})
      before = for position <- 0..2, do: attach_image(comment, position).id

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      upload_photo(lv, "one.jpg")
      upload_photo(lv, "two.jpg")

      html = submit_composer(lv, "Five photos")

      assert html =~ "A reply can have at most 4 photos."
      assert image_ids(comment) == before
      assert Revix.Repo.get!(Entries.Entry, comment.id).content == "Three photos"
    end

    test "an image-only reply saves with blank text", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn)

      comment =
        comment_fixture(scope, checkin)
        |> Ecto.Changeset.change(content: nil, content_html: nil)
        |> Revix.Repo.update!()

      image = attach_image(comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      html = submit_composer(lv, "")

      refute html =~ "Couldn&#39;t save your edit"
      assert image_ids(comment) == [image.id]
      assert %DateTime{} = Revix.Repo.get!(Entries.Entry, comment.id).modified_at_utc
    end

    test "removing every image while the text is blank is refused", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn)
      comment = comment_fixture(scope, checkin, %{"content" => "Hi"})
      image = attach_image(comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, image)
      html = submit_composer(lv, "")

      assert html =~ "Couldn&#39;t save your edit. Content can&#39;t be blank."
      assert image_ids(comment) == [image.id]
      assert Revix.Repo.get!(Entries.Entry, comment.id).content == "Hi"
    end

    test "a staged removal of another entry's image is ignored", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn)
      comment = comment_fixture(scope, checkin, %{"content" => "Mine"})
      own = attach_image(comment)
      other_comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Theirs"})
      foreign = attach_image(other_comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, comment)
      render_click(lv, "toggle_image_removal", %{"image-id" => foreign.id})
      submit_composer(lv, "Mine, edited")

      assert image_ids(other_comment) == [foreign.id]
      assert image_ids(comment) == [own.id]
    end

    test "enqueues exactly one Update, only after the new image is attached", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in(conn, :contributor)
      comment = comment_fixture(scope, checkin)
      removed = attach_image(comment)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      report_delivery_jobs_at_attach(lv)
      open_editor(lv, comment)
      toggle_removal(lv, removed)
      upload_photo(lv)
      submit_composer(lv, "Swapped the photo")

      assert_received {:delivery_jobs_at_attach, ["Create"]}

      assert [_] =
               all_enqueued(
                 worker: Revix.Workers.DeliverEntryWorker,
                 args: %{"entry_id" => comment.id, "activity_type" => "Update"}
               )

      refute has_element?(lv, "#note-#{comment.id} img[src*='#{removed.id}']")
    end
  end

  # ── Drafts ─────────────────────────────────────────────────────────────────

  describe "drafts" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    defp type_draft(lv, content),
      do: lv |> form("#composer-form", %{content: content}) |> render_change()

    defp close_dialog(lv), do: lv |> element("#composer-close") |> render_click()

    test "closing keeps the reply being written", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      type_draft(lv, "Half written")
      close_dialog(lv)
      refute has_element?(lv, "#composer")

      open_reply(lv, checkin)
      assert has_element?(lv, "#composer-content", "Half written")
      refute has_element?(lv, "#composer-submit[disabled]")
    end

    test "each reply keeps its own draft", %{conn: conn, checkin: checkin, token: token} do
      parent = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Parent"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      type_draft(lv, "For the entry")
      open_reply(lv, parent)
      refute has_element?(lv, "#composer-content", "For the entry")
      type_draft(lv, "For the parent")
      close_dialog(lv)

      open_reply(lv, checkin)
      assert has_element?(lv, "#composer-content", "For the entry")
      open_reply(lv, parent)
      assert has_element?(lv, "#composer-content", "For the parent")
    end

    test "a posted reply leaves no draft behind", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      type_draft(lv, "Posted")
      close_dialog(lv)
      open_reply(lv, checkin)
      submit_composer(lv, "Posted")

      open_reply(lv, checkin)
      refute has_element?(lv, "#composer-content", "Posted")
      assert has_element?(lv, "#composer-submit[disabled]")
    end

    test "a blanked draft is forgotten", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      type_draft(lv, "Something")
      render_change(lv, "validate", %{"content" => "   "})
      close_dialog(lv)

      open_reply(lv, checkin)
      refute has_element?(lv, "#composer-photos-dropped")
      assert lv |> element("#composer-content") |> render() =~ ~r/<textarea[^>]*><\/textarea>/
    end

    test "a blanked edit goes back to the reply's own words", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)
      type_draft(lv, "")
      close_dialog(lv)

      open_editor(lv, mine)
      assert has_element?(lv, "#composer-content", "Original")
    end

    test "a blanked edit still keeps its photo removals", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Original"})
      image = attach_image(mine)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)
      type_draft(lv, "")
      toggle_removal(lv, image)
      close_dialog(lv)

      open_editor(lv, mine)
      assert has_element?(lv, "#edit-image-#{image.id}[data-removed='true']")
    end

    test "closing keeps an unsaved edit, and saving it clears the draft", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_editor(lv, mine)
      type_draft(lv, "Changed my mind")
      close_dialog(lv)

      open_editor(lv, mine)
      assert has_element?(lv, "#composer-content", "Changed my mind")
      submit_composer(lv, "Saved words")

      open_editor(lv, mine)
      assert has_element?(lv, "#composer-content", "Saved words")
      refute has_element?(lv, "#composer-content", "Changed my mind")
    end

    test "says so when photos were dropped on closing", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      type_draft(lv, "With a photo")
      upload_photo(lv)
      close_dialog(lv)

      open_reply(lv, checkin)
      assert has_element?(lv, "#composer-content", "With a photo")
      assert has_element?(lv, "#composer-photos-dropped", "weren't kept")
      refute has_element?(lv, "#composer-form [id^='upload-entry-']")

      close_dialog(lv)
      open_reply(lv, checkin)
      refute has_element?(lv, "#composer-photos-dropped")
    end

    test "a photo-only draft is remembered for its photos", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      upload_photo(lv)
      close_dialog(lv)

      open_reply(lv, checkin)
      assert has_element?(lv, "#composer-photos-dropped")
    end
  end

  # ── Focus after actions ────────────────────────────────────────────────────

  describe "focus after actions" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    test "deleting moves focus to the deleted reply's placeholder", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      lv |> element("#delete-note-#{mine.id}") |> render_click()
      render(lv)

      id = "note-#{mine.id}"
      assert_push_event(lv, "focus-element", %{id: ^id})
      assert has_element?(lv, "#note-#{mine.id}[data-tombstoned][tabindex='-1']")
    end

    test "a refused delete moves focus nowhere", %{conn: conn, checkin: checkin, token: token} do
      theirs = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_click(lv, "delete_note", %{"note_id" => theirs.id})

      refute_push_event(lv, "focus-element", %{id: _})
    end

    test "showing earlier replies moves focus to the first of them", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      one = comment_fixture(person_scope_fixture(), checkin)
      two = reply_fixture(person_scope_fixture(), one)
      three = reply_fixture(person_scope_fixture(), two)
      focus = reply_fixture(person_scope_fixture(), three)

      {:ok, lv, _html} = mount_conversation(conn, focus, token)

      [click] =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#show-earlier-replies")
        |> LazyHTML.attribute("phx-click")

      assert ["focus", %{"to" => "#earlier-replies > li:first-child"}] in Jason.decode!(click)
    end
  end

  # ── Accessible names ───────────────────────────────────────────────────────

  describe "row button names" do
    setup %{conn: conn} do
      {conn, token, scope} = sign_in(conn)
      %{conn: conn, token: token, scope: scope}
    end

    defp label(lv, selector) do
      [label] =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(selector)
        |> LazyHTML.attribute("aria-label")

      label
    end

    defp name_of(scope),
      do: RevixWeb.ConversationComponents.author_name(scope.person, scope.person.uri)

    test "name whose reply they act on", %{conn: conn, checkin: checkin, token: token} do
      other = person_scope_fixture()
      note = comment_fixture(other, checkin)
      name = name_of(other)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert label(lv, "#reply-to-#{note.id}") == "Reply to #{name}"
      assert label(lv, "#like-#{note.id}") == "Like reply by #{name}"
    end

    test "include the counts", %{conn: conn, checkin: checkin, token: token, scope: scope} do
      other = person_scope_fixture()
      note = comment_fixture(other, checkin)
      reply_fixture(person_scope_fixture(), note)
      {:ok, _} = Likes.like_entry(scope, note.uri, "UTC", checkin.context)
      name = name_of(other)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert label(lv, "#reply-to-#{note.id}") == "Reply to #{name}, 1 reply"
      assert label(lv, "#like-#{note.id}") == "Unlike reply by #{name}, 1 like"
    end

    test "pluralize the counts", %{conn: conn, checkin: checkin, token: token} do
      other = person_scope_fixture()
      note = comment_fixture(other, checkin)
      reply_fixture(person_scope_fixture(), note)
      reply_fixture(person_scope_fixture(), note)

      for _ <- 1..2 do
        {:ok, _} = Likes.like_entry(person_scope_fixture(), note.uri, "UTC", checkin.context)
      end

      name = name_of(other)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      assert label(lv, "#reply-to-#{note.id}") == "Reply to #{name}, 2 replies"
      assert label(lv, "#like-#{note.id}") == "Like reply by #{name}, 2 likes"
    end

    test "edit and delete name the reply by its time", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin)
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      [time] =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#note-#{mine.id} [data-note-link] time")
        |> LazyHTML.text()
        |> List.wrap()
        |> Enum.map(&String.trim/1)

      assert time != ""
      assert label(lv, "#edit-note-#{mine.id}") == "Edit your reply from #{time}"
      assert label(lv, "#delete-note-#{mine.id}") == "Delete your reply from #{time}"
    end
  end

  # ── Status messages ────────────────────────────────────────────────────────

  describe "status messages" do
    test "a refused delete says why", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn)
      theirs = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      assert has_element?(lv, "#conversation-notice[role='status']")
      refute has_element?(lv, "#conversation-notice", "Not authorized")

      render_click(lv, "delete_note", %{"note_id" => theirs.id})
      assert has_element?(lv, "#conversation-notice", "Not authorized.")
    end

    test "a delete of a missing reply says so", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      render_click(lv, "delete_note", %{"note_id" => "nonexistent"})

      assert has_element?(lv, "#conversation-notice", "Reply not found.")
    end

    test "the next action clears it", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn)
      mine = comment_fixture(scope, checkin)
      other = comment_fixture(person_scope_fixture(), checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)

      for action <- [
            fn -> lv |> element("#like-#{other.id}") |> render_click() end,
            fn -> lv |> element("#like-#{other.id}") |> render_click() end,
            fn -> lv |> element("#delete-note-#{mine.id}") |> render_click() end
          ] do
        render_click(lv, "delete_note", %{"note_id" => "nonexistent"})
        assert has_element?(lv, "#conversation-notice", "Reply not found.")
        action.()
        render(lv)
        refute has_element?(lv, "#conversation-notice", "Reply not found.")
      end
    end

    test "an event from a signed-out viewer says to sign in", %{conn: conn, checkin: checkin} do
      {:ok, lv, _html} = mount_conversation(conn, checkin)
      render_hook(lv, "open_composer", %{"parent_uri" => checkin.uri})

      assert has_element?(lv, "#conversation-notice", "You must sign in to do that.")
    end
  end

  # ── Composer details ───────────────────────────────────────────────────────

  describe "composer details" do
    test "the counter says what it counts and describes the text box", %{
      conn: conn,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in(conn)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      assert has_element?(lv, "#composer-remaining", "characters left")
      assert has_element?(lv, "#composer-content[aria-describedby='composer-remaining']")
    end

    test "an owner's text box points at no counter", %{conn: conn, checkin: checkin} do
      {conn, token, _scope} = sign_in(conn, :owner)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)

      refute has_element?(lv, "#composer-content[aria-describedby]")
    end

    test "the submit button says what it is doing", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn, :owner)
      mine = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      assert has_element?(lv, "#composer-submit[phx-disable-with='Posting…']", "Reply")

      upload_file(lv, "slow.jpg", File.read!("test/support/fixtures/test.jpg"), 50)
      assert has_element?(lv, "#composer-submit[disabled]", "Uploading…")

      open_editor(lv, mine)
      assert has_element?(lv, "#composer-submit[phx-disable-with='Saving…']", "Save")
    end

    test "the photo picker is called the same in both modes", %{conn: conn, checkin: checkin} do
      {conn, token, scope} = sign_in(conn, :owner)
      mine = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      assert has_element?(lv, ~s(#composer-form input[type="file"][aria-label="Add photos"]))
      open_editor(lv, mine)
      assert has_element?(lv, ~s(#composer-form input[type="file"][aria-label="Add photos"]))
    end
  end

  # ── Browser time zone ──────────────────────────────────────────────────────

  describe "browser time zone from connect params" do
    setup %{conn: conn} do
      {conn, token, _scope} = sign_in(conn)
      %{conn: conn, token: token}
    end

    defp authored(checkin, content) do
      checkin |> Entries.Conversations.get_conversation() |> Enum.find(&(&1.content == content))
    end

    test "a reply takes the browser zone", %{conn: conn, checkin: checkin, token: token} do
      conn = put_connect_params(conn, %{"timezone" => "America/Denver"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      submit_composer(lv, "Mountain time")

      note = authored(checkin, "Mountain time")
      assert note.published_tz == "America/Denver"

      assert note.published_at_local ==
               note.published_at_utc
               |> DateTime.shift_zone!("America/Denver")
               |> DateTime.to_naive()
    end

    test "an unknown zone falls back to Etc/UTC", %{conn: conn, checkin: checkin, token: token} do
      conn = put_connect_params(conn, %{"timezone" => "Mars/Olympus_Mons"})

      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      submit_composer(lv, "Nowhere time")

      assert authored(checkin, "Nowhere time").published_tz == "Etc/UTC"
    end

    test "no zone falls back to Etc/UTC", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_conversation(conn, checkin, token)
      open_reply(lv, checkin)
      submit_composer(lv, "No zone")

      assert authored(checkin, "No zone").published_tz == "Etc/UTC"
    end
  end
end
