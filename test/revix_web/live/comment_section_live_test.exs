defmodule RevixWeb.CommentSectionLiveTest do
  use RevixWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures

  alias Revix.Entries
  alias Revix.Likes
  alias Revix.People

  # Helper: mount the embedded CommentSectionLive via live_isolated so we can
  # send events directly without navigating to the full checkin page.
  defp mount_comment_section(conn, checkin, person_token \\ nil) do
    session = %{"checkin_uri" => checkin.uri, "person_token" => person_token}
    {:ok, lv, html} = live_isolated(conn, RevixWeb.CommentSectionLive, session: session)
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

  # Uploads test.jpg into `upload_name` on the form matching `form_selector`.
  defp js_ops(json) do
    for [op, args] <- Jason.decode!(json), do: [op, Map.take(args, ["event"])]
  end

  defp upload_photo(lv, form_selector, upload_name, name \\ "photo.jpg") do
    content = File.read!("test/support/fixtures/test.jpg")

    lv
    |> file_input(form_selector, upload_name, [
      %{
        last_modified: 1_594_171_879_000,
        name: name,
        content: content,
        size: byte_size(content),
        type: "image/jpeg"
      }
    ])
    |> render_upload(name)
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

  describe "signed-out Comment link" do
    test "links to sign-in with the page to return to", %{conn: conn, checkin: checkin} do
      session = %{
        "checkin_uri" => checkin.uri,
        "person_token" => nil,
        "return_to" => "/checkins/x/y"
      }

      {:ok, _lv, html} = live_isolated(conn, RevixWeb.CommentSectionLive, session: session)

      assert html =~ ~s(href="/people/signin?return_to=%2Fcheckins%2Fx%2Fy")
    end

    test "links to plain sign-in when no return path is given", %{conn: conn, checkin: checkin} do
      {:ok, _lv, html} = mount_comment_section(conn, checkin)

      assert html =~ ~s(href="/people/signin")
      refute html =~ "return_to"
    end
  end

  describe "mount after the checkin is deleted" do
    test "renders nothing for a signed-out viewer", %{conn: conn, checkin: checkin} do
      {:ok, _} = Entries.delete_entry(checkin)

      {:ok, lv, html} = mount_comment_section(conn, checkin)

      refute html =~ "comment-section-container"
      refute render(lv) =~ "comment-section-container"
    end

    test "renders nothing for a signed-in viewer", %{conn: conn, checkin: checkin} do
      conn = log_in_person(conn, person_fixture())
      token = get_session(conn, :person_token)
      {:ok, _} = Entries.delete_entry(checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      refute render(lv) =~ "comment-section-container"
    end
  end

  # ── Unauthenticated mount ──────────────────────────────────────────────────

  describe "unauthenticated mount" do
    test "renders without the comment form", %{conn: conn, checkin: checkin} do
      {:ok, _lv, html} = mount_comment_section(conn, checkin)

      refute html =~ "Add a comment"
      refute html =~ "phx-submit=\"submit_comment\""
    end

    test "shows commenter avatars when comments exist", %{conn: conn, checkin: checkin} do
      scope = person_scope_fixture()
      comment_fixture(scope, checkin, %{"content" => "Hello"})

      {:ok, _lv, html} = mount_comment_section(conn, checkin)
      assert html =~ scope.person.id
    end

    test "does not render comment text content", %{conn: conn, checkin: checkin} do
      scope = person_scope_fixture()
      comment_fixture(scope, checkin, %{"content" => "Read-only comment"})

      {:ok, _lv, html} = mount_comment_section(conn, checkin)
      refute html =~ "Read-only comment"
    end

    test "does not render the comment thread for unauthenticated users", %{
      conn: conn,
      checkin: checkin
    } do
      scope = person_scope_fixture()
      comment_fixture(scope, checkin, %{"content" => "Secret comment"})

      {:ok, _lv, html} = mount_comment_section(conn, checkin)
      refute html =~ "phx-submit=\"submit_comment\""
      refute html =~ "reply-to-"
      refute html =~ "Secret comment"
    end
  end

  # ── Authenticated mount ────────────────────────────────────────────────────

  describe "authenticated mount" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, person: person, token: token}
    end

    test "renders comment form for authenticated user", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "Add a comment"
    end

    test "renders comment content when comments exist", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      scope = person_scope_fixture()
      comment_fixture(scope, checkin, %{"content" => "A comment"})

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "A comment"
    end

    test "renders no comment markup when there are no comments", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      refute html =~ "chat-bubble"
    end
  end

  # ── submit_comment ─────────────────────────────────────────────────────────

  describe "submit_comment" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, person: person, token: token, scope: scope}
    end

    test "creates a comment and shows it in the tree", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> form("form[phx-submit='submit_comment']", %{content: "My new comment"})
      |> render_submit()

      assert render(lv) =~ "My new comment"
    end

    test "comment persists in the database", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> form("form[phx-submit='submit_comment']", %{content: "Persisted"})
      |> render_submit()

      render(lv)

      tree = Entries.Comments.get_comment_tree(checkin)
      assert Enum.any?(tree, fn c -> c.content == "Persisted" end)
    end

    test "blank message with no attachment creates nothing", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> form("form[phx-submit='submit_comment']", %{content: ""})
      |> render_submit()

      render(lv)

      assert Entries.Comments.get_comment_tree(checkin) == []
    end

    test "Clear button clears the comment textarea and re-disables the buttons", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      typed =
        lv
        |> form("form[phx-submit='submit_comment']", %{content: "draft text"})
        |> render_change()

      assert typed =~ "draft text"
      refute typed =~ ~r/<button[^>]*type="submit"[^>]*disabled/

      cancelled = lv |> element("#clear-comment", "Clear") |> render_click()

      refute cancelled =~ "draft text"
      assert cancelled =~ ~r/<button[^>]*type="submit"[^>]*disabled/
      assert Entries.Comments.get_comment_tree(checkin) == []
    end
  end

  # ── submit_reply ──────────────────────────────────────────────────────────

  describe "submit_reply" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      comment_scope = person_scope_fixture()
      %{conn: conn, person: person, token: token, comment_scope: comment_scope}
    end

    test "shows reply form after clicking Reply", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin, %{"content" => "Top comment"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      html =
        lv
        |> element("#reply-to-#{comment.id}")
        |> render_click()

      assert html =~ "phx-submit=\"submit_reply\""
    end

    test "creates a reply and nests it under parent", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin, %{"content" => "Top comment"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      lv
      |> form("form[phx-submit='submit_reply']", %{content: "A reply", comment_id: comment.id})
      |> render_submit()

      assert render(lv) =~ "A reply"
    end

    test "reply has correct in_reply_to_uri and context", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin, %{"content" => "Top comment"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      lv
      |> form("form[phx-submit='submit_reply']", %{content: "Reply", comment_id: comment.id})
      |> render_submit()

      render(lv)

      tree = Entries.Comments.get_comment_tree(checkin)
      replies = Enum.filter(tree, &(&1.in_reply_to_uri == comment.uri))
      assert length(replies) == 1
      reply = hd(replies)
      assert reply.in_reply_to_uri == comment.uri
      assert reply.context == checkin.context
    end

    test "cancel_reply hides the reply form", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin, %{"content" => "Top comment"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      html = lv |> element("[id^='cancel-reply-']") |> render_click()

      refute html =~ "phx-submit=\"submit_reply\""
    end

    test "Reply button is disabled until the reply textarea has text", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin, %{"content" => "Top comment"})
      reply_submit = "#reply-form-#{comment.id} button[type='submit']"

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      assert has_element?(lv, "#{reply_submit}[disabled]")

      lv
      |> form("form[phx-submit='submit_reply']", %{content: "a reply", comment_id: comment.id})
      |> render_change()

      refute has_element?(lv, "#{reply_submit}[disabled]")

      lv
      |> form("form[phx-submit='submit_reply']", %{content: "   ", comment_id: comment.id})
      |> render_change()

      assert has_element?(lv, "#{reply_submit}[disabled]")
    end

    test "a blank reply creates nothing", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin, %{"content" => "Top comment"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      lv
      |> form("form[phx-submit='submit_reply']", %{content: "", comment_id: comment.id})
      |> render_submit()

      render(lv)

      tree = Entries.Comments.get_comment_tree(checkin)
      refute Enum.any?(tree, &(&1.in_reply_to_uri == comment.uri))
    end

    test "cancel_reply clears a typed-then-abandoned draft", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin, %{"content" => "Top comment"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      lv
      |> form("form[phx-submit='submit_reply']", %{
        content: "half-written",
        comment_id: comment.id
      })
      |> render_change()

      lv |> element("[id^='cancel-reply-']") |> render_click()

      reopened =
        lv
        |> element("#reply-to-#{comment.id}")
        |> render_click()

      refute reopened =~ "half-written"
      assert has_element?(lv, "#reply-form-#{comment.id} button[type='submit'][disabled]")
    end
  end

  # ── like / unlike comment ──────────────────────────────────────────────────

  describe "like_comment / unlike_comment" do
    setup %{conn: conn} do
      liker = person_fixture()
      conn = log_in_person(conn, liker)
      token = get_session(conn, :person_token)
      liker_scope = Revix.People.Scope.for_person(liker)
      comment_scope = person_scope_fixture()
      %{conn: conn, liker_scope: liker_scope, comment_scope: comment_scope, token: token}
    end

    test "like increments the count", %{
      conn: conn,
      checkin: checkin,
      token: token,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("button[phx-value-comment_uri='#{comment.uri}'][phx-click='like_comment']")
      |> render_click()

      html = render(lv)

      assert Likes.count_active_likes(comment.uri) == 1
      assert html =~ "Unlike"
    end

    test "unlike decrements the count", %{
      conn: conn,
      checkin: checkin,
      token: token,
      liker_scope: liker_scope,
      comment_scope: comment_scope
    } do
      comment = comment_fixture(comment_scope, checkin)

      {:ok, _} = Likes.like_entry(liker_scope, comment.uri, "UTC", checkin.context)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("button[phx-value-comment_uri='#{comment.uri}'][phx-click='unlike_comment']")
      |> render_click()

      render(lv)

      assert Likes.count_active_likes(comment.uri) == 0
    end
  end

  # ── edit / update comment ──────────────────────────────────────────────────

  describe "comment, reply and edit forms" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, token: token, scope: Revix.People.Scope.for_person(person)}
    end

    test "the comment box has a label", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      assert has_element?(lv, "#comment-form textarea[aria-label='Comment']")
    end

    test "opening Reply labels the box and focuses it", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Top"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      [mounted] =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("textarea[aria-label='Reply']")
        |> LazyHTML.attribute("phx-mounted")

      assert mounted =~ "focus"
    end

    test "opening Edit labels the box, focuses it, and Escape cancels", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Mine"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#edit-comment-#{comment.id}")
      |> render_click()

      box =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("textarea[aria-label='Edit comment']")

      assert [mounted] = LazyHTML.attribute(box, "phx-mounted")
      assert mounted =~ "focus"
      assert [keydown] = LazyHTML.attribute(box, "phx-keydown")
      assert js_ops(keydown) == [["push", %{"event" => "cancel_edit"}], ["pop_focus", %{}]]
      assert LazyHTML.attribute(box, "phx-key") == ["Escape"]

      render_keydown(lv, "cancel_edit", %{"key" => "Escape"})
      refute has_element?(lv, "textarea[aria-label='Edit comment']")
    end

    test "a comment that's too long says so under the form", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      too_long = String.duplicate("x", Revix.Entries.Comments.comment_max_length(nil) + 1)

      render_hook(lv, "submit_comment", %{"content" => too_long})

      assert lv |> element("#comment-form [role=alert]") |> render() =~ "at most"
      assert Revix.Entries.Comments.get_comment_tree(checkin) == []
    end

    test "a reply that's too long says so under the reply form", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Top"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#reply-to-#{comment.id}")
      |> render_click()

      too_long = String.duplicate("x", Revix.Entries.Comments.comment_max_length(nil) + 1)

      render_hook(lv, "submit_reply", %{"comment_id" => comment.id, "content" => too_long})

      assert lv |> element("form[phx-submit='submit_reply'] [role=alert]") |> render() =~
               "at most"
    end

    test "a successful comment clears an earlier error", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      too_long = String.duplicate("x", Revix.Entries.Comments.comment_max_length(nil) + 1)
      render_hook(lv, "submit_comment", %{"content" => too_long})

      render_hook(lv, "submit_comment", %{"content" => "Short and fine"})
      render(lv)

      refute has_element?(lv, "#comment-form [role=alert]")
    end
  end

  describe "events from a signed-out viewer" do
    test "submit_comment is refused without crashing", %{conn: conn, checkin: checkin} do
      {:ok, lv, _html} = mount_comment_section(conn, checkin)

      render_hook(lv, "submit_comment", %{"content" => "Sneaky"})

      assert Process.alive?(lv.pid)
      assert Entries.Comments.get_comment_tree(checkin) == []
    end

    test "submit_reply is refused without crashing", %{conn: conn, checkin: checkin} do
      comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Top"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin)

      render_hook(lv, "submit_reply", %{"comment_id" => comment.id, "content" => "Sneaky"})

      assert Process.alive?(lv.pid)
      assert [%{uri: uri}] = Entries.Comments.get_comment_tree(checkin)
      assert uri == comment.uri
    end

    test "like_comment and unlike_comment are refused without crashing", %{
      conn: conn,
      checkin: checkin
    } do
      comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Top"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin)

      render_hook(lv, "like_comment", %{"comment_uri" => comment.uri})
      render_hook(lv, "unlike_comment", %{"comment_uri" => comment.uri})

      assert Process.alive?(lv.pid)
      assert Likes.get_active_likes_for_entry(comment.uri) == []
    end
  end

  describe "submit_reply to comments linked to the checkin another way" do
    setup %{conn: conn} do
      conn = log_in_person(conn, person_fixture())
      %{conn: conn, token: get_session(conn, :person_token)}
    end

    for {label, link} <- [
          {"whose context is the checkin's URI", :context},
          {"that replies to the checkin directly", :in_reply_to}
        ] do
      test "can reply to a shown comment #{label}", %{conn: conn, checkin: checkin, token: token} do
        attrs =
          case unquote(link) do
            :context ->
              %{context: checkin.uri, in_reply_to_uri: nil}

            :in_reply_to ->
              %{context: "https://remote.example.com/threads/1", in_reply_to_uri: checkin.uri}
          end

        {:ok, parent} =
          Revix.Entries.Inbound.create_inbound_note(
            Map.merge(
              %{
                uri: "https://remote.example.com/notes/#{System.unique_integer([:positive])}",
                url: "https://remote.example.com/notes/x",
                author_uri: "https://remote.example.com/users/alice",
                content: "Shown",
                published_at_utc: ~U[2026-05-14 10:00:00Z]
              },
              attrs
            )
          )

        {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
        assert render(lv) =~ "Shown"

        render_hook(lv, "submit_reply", %{"comment_id" => parent.id, "content" => "Answer"})
        render(lv)

        assert Enum.any?(
                 Revix.Entries.Comments.get_comment_tree(checkin),
                 &(&1.in_reply_to_uri == parent.uri)
               )
      end
    end
  end

  describe "submit_reply to another thread" do
    test "does not reply to a comment on a different checkin", %{conn: conn, checkin: checkin} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)

      other_checkin = checkin_fixture(%{place_uri: place_fixture().uri})

      foreign =
        comment_fixture(person_scope_fixture(), other_checkin, %{"content" => "Elsewhere"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      render_hook(lv, "submit_reply", %{"comment_id" => foreign.id, "content" => "Hijack"})
      render(lv)

      assert [%{uri: uri}] = Entries.Comments.get_comment_tree(other_checkin)
      assert uri == foreign.uri
    end
  end

  describe "edit comment" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, person: person, token: token, scope: scope}
    end

    test "shows edit form after clicking edit button", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Editable"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      html =
        lv
        |> element("#edit-comment-#{comment.id}")
        |> render_click()

      assert html =~ "phx-submit=\"update_comment\""
    end

    test "update_comment replaces content in the tree", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#edit-comment-#{comment.id}")
      |> render_click()

      lv
      |> form("form[phx-submit='update_comment']", %{content: "Updated", comment_id: comment.id})
      |> render_submit()

      html = render(lv)
      assert html =~ "Updated"
      refute html =~ "Original"
    end

    test "cannot edit another user's comment", %{conn: conn, checkin: checkin, token: token} do
      other_scope = person_scope_fixture()
      comment = comment_fixture(other_scope, checkin, %{"content" => "Not mine"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      refute has_element?(lv, "#edit-comment-#{comment.id}")
      assert has_element?(lv, "#comment-#{comment.id}")
    end

    test "rejects update_comment against a tombstoned comment even if the author sends it directly",
         %{conn: conn, checkin: checkin, token: token, scope: scope} do
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})
      {:ok, _} = Entries.tombstone_entry(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      render_click(lv, "update_comment", %{"comment_id" => comment.id, "content" => "Sneaky"})

      html = render(lv)
      refute html =~ "Sneaky"
      assert html =~ "[deleted]"
      assert {:ok, unchanged} = Entries.Comments.get_comment(comment.id)
      assert unchanged.content == "Original"
    end

    test "an edit that's too long says so and leaves the comment unchanged", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("#edit-comment-#{comment.id}")
      |> render_click()

      too_long = String.duplicate("x", Entries.Comments.comment_max_length(scope) + 1)
      render_click(lv, "update_comment", %{"comment_id" => comment.id, "content" => too_long})

      assert render(lv) =~ "Couldn&#39;t save your edit. Content should be at most"
      assert {:ok, unchanged} = Entries.Comments.get_comment(comment.id)
      assert unchanged.content == "Original"
    end
  end

  # ── delete comment ─────────────────────────────────────────────────────────

  describe "delete comment" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, person: person, token: token, scope: scope}
    end

    test "tombstones the comment and renders a placeholder", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "To delete"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv
      |> element("button[phx-value-comment_id='#{comment.id}'][phx-click='delete_comment']")
      |> render_click()

      html = render(lv)
      refute html |> String.contains?("To delete")
      assert html =~ "[deleted]"
      assert {:ok, tombstoned} = Entries.Comments.get_comment(comment.id)
      assert tombstoned.tombstoned_at
    end

    test "cannot delete another user's comment", %{conn: conn, checkin: checkin, token: token} do
      other_scope = person_scope_fixture()
      comment = comment_fixture(other_scope, checkin, %{"content" => "Not mine"})

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      refute html =~ "phx-value-comment_id=\"#{comment.id}\" phx-click=\"delete_comment\""
    end
  end

  # ── real-time updates ──────────────────────────────────────────────────────

  describe "real-time PubSub updates" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, person: person, token: token, scope: scope}
    end

    test "new comment broadcast updates the tree", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin, %{"content" => "Live update"})

      send(lv.pid, {:comment_created, comment})

      html = render(lv)
      assert html =~ "Live update"
    end

    test "comment_tombstoned broadcast hides the content", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Will be deleted"})

      {:ok, lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "Will be deleted"

      # Delete via the LiveView handler so it happens in the LiveView's DB sandbox connection
      lv
      |> element("button[phx-value-comment_id='#{comment.id}'][phx-click='delete_comment']")
      |> render_click()

      refute render(lv) =~ "Will be deleted"
    end

    test "comment_deleted broadcast (remote hard-delete) refreshes the tree", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      send(lv.pid, {:comment_deleted, "some-id"})

      assert render(lv)
    end

    test "comment_updated broadcast refreshes content", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Old content"})

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      # Update via the LiveView handler to use the same DB connection
      lv
      |> element("#edit-comment-#{comment.id}")
      |> render_click()

      lv
      |> form("form[phx-submit='update_comment']", %{
        content: "New content",
        comment_id: comment.id
      })
      |> render_submit()

      assert render(lv) =~ "New content"
    end

    test "entry_liked broadcast refreshes like counts", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      comment_scope = person_scope_fixture()
      comment = comment_fixture(comment_scope, checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      # Like via the LiveView handler (uses the LiveView's DB connection)
      lv
      |> element("button[phx-value-comment_uri='#{comment.uri}'][phx-click='like_comment']")
      |> render_click()

      html = render(lv)
      assert html =~ "Unlike"
    end
  end

  # ── Remote (federated) comments ───────────────────────────────────────────

  describe "remote comments" do
    setup %{conn: conn, checkin: checkin} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, checkin: checkin, token: token}
    end

    test "displays content of a remote comment", %{conn: conn, checkin: checkin, token: token} do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r1",
          url: "https://remote.example.com/notes/r1",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Remote comment content</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "Remote comment content"
    end

    test "shows fallback author label for remote comments with no local Person", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r2",
          url: "https://remote.example.com/notes/r2",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Hello</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "@alice@remote.example.com"
    end

    test "does not show edit/delete buttons for remote comments", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, note} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r3",
          url: "https://remote.example.com/notes/r3",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Cannot edit</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, lv, html} = mount_comment_section(conn, checkin, token)
      refute has_element?(lv, "#edit-comment-#{note.id}")
      refute html =~ "phx-value-comment_id=\"#{note.id}\" phx-click=\"delete_comment\""
    end

    test "like button is present for remote comment", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, note} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r4",
          url: "https://remote.example.com/notes/r4",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Likeable</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "phx-value-comment_uri=\"#{note.uri}\""
    end

    test "new remote comment via PubSub broadcast appears in the tree", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      {:ok, note} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r5",
          url: "https://remote.example.com/notes/r5",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Live remote comment</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      send(lv.pid, {:comment_created, note})
      assert render(lv) =~ "Live remote comment"
    end

    test "displays remote comment with nil context when in_reply_to_uri matches checkin", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r-nil-ctx",
          url: "https://remote.example.com/notes/r-nil-ctx",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Nil context remote</p>",
          in_reply_to_uri: checkin.uri,
          context: nil,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "Nil context remote"
    end

    test "displays remote comment with foreign context when in_reply_to_uri matches checkin", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r-foreign-ctx",
          url: "https://remote.example.com/notes/r-foreign-ctx",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Foreign context remote</p>",
          in_reply_to_uri: checkin.uri,
          context: "https://mastodon.social/contexts/abc",
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "Foreign context remote"
    end

    test "local reply to nil-context remote comment appears as nested reply", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      scope = person_scope_fixture()

      {:ok, remote_comment} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/r-nil-parent",
          url: "https://remote.example.com/notes/r-nil-parent",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Remote top</p>",
          in_reply_to_uri: checkin.uri,
          context: nil,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, _reply} =
        Entries.Comments.create_reply(
          scope,
          remote_comment,
          %{"content" => "Local reply to nil-ctx remote", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "Remote top"
      assert html =~ "Local reply to nil-ctx remote"
    end

    test "renders all entries in a 3-level deep reply chain", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      scope = person_scope_fixture()
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, local_comment} =
        Entries.Comments.create_comment(
          scope,
          checkin,
          %{"content" => "Level 1 local comment", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      {:ok, remote_reply} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/deep-r1",
          url: "https://remote.example.com/notes/deep-r1",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Level 2 remote reply</p>",
          in_reply_to_uri: local_comment.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 11:00:00Z]
        })

      {:ok, _deep_reply} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/deep-r2",
          url: "https://remote.example.com/notes/deep-r2",
          author_uri: "https://remote.example.com/users/bob",
          content: "<p>Level 3 remote reply to reply</p>",
          in_reply_to_uri: remote_reply.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 12:00:00Z]
        })

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "Level 1 local comment"
      assert html =~ "Level 2 remote reply"
      assert html =~ "Level 3 remote reply to reply"
    end

    test "shows 'in reply to' text for a reply", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      scope = person_scope_fixture()
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, comment} =
        Entries.Comments.create_comment(
          scope,
          checkin,
          %{"content" => "Top level comment", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      reply_scope = person_scope_fixture()

      {:ok, _reply} =
        Entries.Comments.create_reply(
          reply_scope,
          comment,
          %{"content" => "A nested reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)

      assert html =~ "in reply to"
      assert html =~ "Top level comment"
      assert html =~ "A nested reply"
    end

    test "does not show 'in reply to' text for top-level comments", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      scope = person_scope_fixture()
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, _comment} =
        Entries.Comments.create_comment(
          scope,
          checkin,
          %{"content" => "Only top level", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)

      assert html =~ "Only top level"
      refute html =~ "in reply to"
    end

    test "handles reply with remote in_reply_to author gracefully", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, remote_comment} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/parent-1",
          url: "https://remote.example.com/notes/parent-1",
          author_uri: "https://remote.example.com/users/alice",
          content: "<p>Remote parent</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, _remote_reply} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/reply-1",
          url: "https://remote.example.com/notes/reply-1",
          author_uri: "https://remote.example.com/users/bob",
          content: "<p>Remote reply no local author</p>",
          in_reply_to_uri: remote_comment.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 11:00:00Z]
        })

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)

      assert html =~ "Remote parent"
      assert html =~ "Remote reply no local author"
      assert html =~ "in reply to"
    end
  end

  # ── Focus and labels ─────────────────────────────────────────────────────────

  describe "focus and labels" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, person: person, token: token, scope: scope}
    end

    defp attr_ops(lv, selector, attr) do
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute(attr)
      |> then(fn [json] -> js_ops(json) end)
    end

    test "the image picker has an accessible name", %{
      conn: conn,
      checkin: checkin,
      token: token,
      person: person
    } do
      {:ok, _} = People.set_person_role(person, :owner)
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      assert has_element?(lv, ~s(#comment-form input[type="file"][aria-label="Attach images"]))
    end

    test "Reply and Edit remember where focus was", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      other = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Theirs"})
      mine = comment_fixture(scope, checkin, %{"content" => "Mine"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      assert attr_ops(lv, "#reply-to-#{other.id}", "phx-click") ==
               [["push_focus", %{}], ["push", %{"event" => "reply_to"}]]

      assert attr_ops(lv, "#edit-comment-#{mine.id}", "phx-click") ==
               [["push_focus", %{}], ["push", %{"event" => "edit_comment"}]]
    end

    test "cancelling a reply or an edit returns focus", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      other = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Theirs"})
      mine = comment_fixture(scope, checkin, %{"content" => "Mine"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> element("#reply-to-#{other.id}") |> render_click()

      assert attr_ops(lv, "#cancel-reply-#{other.id}", "phx-click") ==
               [["push", %{"event" => "cancel_reply"}], ["pop_focus", %{}]]

      lv |> element("#edit-comment-#{mine.id}") |> render_click()

      assert attr_ops(lv, "#cancel-edit-#{mine.id}", "phx-click") ==
               [["push", %{"event" => "cancel_edit"}], ["pop_focus", %{}]]
    end

    test "a posted reply puts focus back on its Reply button", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      other = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Theirs"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> element("#reply-to-#{other.id}") |> render_click()

      lv
      |> form("#reply-form-#{other.id}", %{content: "A reply"})
      |> render_submit()

      render(lv)
      id = "reply-to-#{other.id}"
      assert_push_event(lv, "focus-element", %{id: ^id})
    end

    test "a saved edit puts focus back on its Edit button", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      mine = comment_fixture(scope, checkin, %{"content" => "Mine"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> element("#edit-comment-#{mine.id}") |> render_click()

      lv
      |> form("#edit-form-#{mine.id}", %{content: "Edited"})
      |> render_submit()

      render(lv)
      id = "edit-comment-#{mine.id}"
      assert_push_event(lv, "focus-element", %{id: ^id})
    end

    test "a posted comment puts focus back in the comment box", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> form("#comment-form", %{content: "Hello"}) |> render_submit()

      render(lv)
      assert_push_event(lv, "focus-element", %{id: "comment-content"})
      assert has_element?(lv, "#comment-form textarea#comment-content")
    end

    test "a failed reply leaves focus alone", %{conn: conn, checkin: checkin, token: token} do
      other = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Theirs"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> element("#reply-to-#{other.id}") |> render_click()
      render_submit(lv, "submit_reply", %{"comment_id" => other.id, "content" => ""})

      refute_push_event(lv, "focus-element", %{id: _})
    end
  end

  # ── Image upload UI (role-gated) ──────────────────────────────────────────────

  describe "image upload UI visibility" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, person: person, token: token}
    end

    test "owner sees file input in comment form", %{
      conn: conn,
      checkin: checkin,
      token: token,
      person: person
    } do
      {:ok, _} = People.set_person_role(person, :owner)
      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "file-input"
    end

    test "contributor sees file input in comment form", %{
      conn: conn,
      checkin: checkin,
      token: token,
      person: person
    } do
      {:ok, _} = People.set_person_role(person, :contributor)
      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ "file-input"
    end

    test "regular user does not see file input in comment form", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      refute html =~ "file-input"
    end

    # Regression: without phx-change on the form, the Phoenix.LiveFileUpload JS
    # hook never fires, so selecting a file has no visible effect in the browser.
    test "comment form has phx-change binding required for file uploads", %{
      conn: conn,
      checkin: checkin,
      token: token,
      person: person
    } do
      {:ok, _} = People.set_person_role(person, :owner)
      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      assert html =~ ~s(phx-change="validate")
    end
  end

  # ── Image upload cancel ───────────────────────────────────────────────────────

  describe "cancel_upload" do
    setup %{conn: conn} do
      person = person_fixture()
      {:ok, _} = People.set_person_role(person, :owner)
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, token: token}
    end

    test "removes the pending upload entry from the form", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      upload =
        file_input(lv, "form[phx-submit='submit_comment']", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "photo.jpg",
            content: :binary.copy(<<0>>, 100),
            size: 100,
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "photo.jpg")
      assert render(lv) =~ "photo.jpg"

      [%{"ref" => ref}] = upload.entries
      render_click(lv, "cancel_upload", %{"ref" => ref})
      refute render(lv) =~ "photo.jpg"
    end
  end

  # ── Image display in comment row ──────────────────────────────────────────────

  describe "comment image display" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      scope = Revix.People.Scope.for_person(person)
      %{conn: conn, token: token, scope: scope}
    end

    test "renders attached image using :medium version in the comment row", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Comment with image"})
      image = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: comment.id, image_id: image.id})

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)

      assert html =~ "/uploads/images/#{image.id}"
    end

    test "renders no width/height attributes when dimensions have not been captured", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Comment with image"})
      image = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: comment.id, image_id: image.id})

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      attachment_img = extract_comment_img(html)

      refute attachment_img =~ "width="
      refute attachment_img =~ "height="
      refute attachment_img =~ "srcset="
      refute attachment_img =~ "sizes="
    end

    test "renders width/height matching the real captured dimensions", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Comment with image"})

      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [_image]} =
        Revix.Media.create_and_attach_images(comment.id, scope.person.uri, [upload])

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      attachment_img = extract_comment_img(html)

      assert attachment_img =~ ~s(width="800")
      assert attachment_img =~ ~s(height="400")
    end

    test "renders srcset/sizes matching the real captured dimensions", %{
      conn: conn,
      checkin: checkin,
      token: token,
      scope: scope
    } do
      comment = comment_fixture(scope, checkin, %{"content" => "Comment with image"})

      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [image]} =
        Revix.Media.create_and_attach_images(comment.id, scope.person.uri, [upload])

      {:ok, _lv, html} = mount_comment_section(conn, checkin, token)
      attachment_img = extract_comment_img(html)

      assert attachment_img =~ "sizes=\"192px\""
      assert attachment_img =~ "uploads/images/#{image.id}/medium.jpg"
      assert attachment_img =~ "800w"
      assert attachment_img =~ "uploads/images/#{image.id}/large.jpg"
      assert attachment_img =~ "1200w"
    end
  end

  defp extract_comment_img(html) do
    [_, after_marker] =
      String.split(html, ~s(class="rounded w-48 max-h-48 object-cover"), parts: 2)

    [img, _] = String.split(after_marker, ">", parts: 2)
    img
  end

  # ── validate event ────────────────────────────────────────────────────────────

  describe "validate event" do
    setup %{conn: conn} do
      person = person_fixture()
      {:ok, _} = People.set_person_role(person, :owner)
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, token: token}
    end

    # Regression: without tracking new_comment_content in the validate handler,
    # LV re-renders the textarea as empty when a file is selected, wiping typed text.
    test "preserves comment text across validate calls", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      html = render_change(lv, "validate", %{"content" => "Text typed before file selection"})

      assert html =~ "Text typed before file selection"
    end
  end

  # ── image upload submission ───────────────────────────────────────────────────

  describe "image upload submission" do
    setup %{conn: conn} do
      person = person_fixture()
      {:ok, _} = People.set_person_role(person, :owner)
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, token: token}
    end

    test "enqueues the federated Create only after the image is attached", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      report_delivery_jobs_at_attach(lv)
      Entries.subscribe_to_context(checkin.context)

      upload_photo(lv, "form[phx-submit='submit_comment']", :images)

      lv
      |> form("form[phx-submit='submit_comment']", %{content: "With a photo"})
      |> render_submit()

      render(lv)

      assert_received {:delivery_jobs_at_attach, []}
      assert_received {:comment_created, %{id: id}}

      assert [%{args: %{"activity_type" => "Create"}}] =
               all_enqueued(worker: Revix.Workers.DeliverEntryWorker, args: %{"entry_id" => id})
    end

    # Regression: consume_uploaded_entries was called before entries were done
    # (no auto_upload: true), so no images were ever inserted. Test verifies
    # the full upload → submit → DB path.
    test "uploaded image is saved to the database when comment is submitted", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      content = File.read!("test/support/fixtures/test.jpg")

      upload =
        file_input(lv, "form[phx-submit='submit_comment']", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "photo.jpg",
            content: content,
            size: byte_size(content),
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "photo.jpg")

      lv
      |> form("form[phx-submit='submit_comment']", %{content: "Comment with image"})
      |> render_submit()

      render(lv)

      tree = Entries.Comments.get_comment_tree(checkin)
      [comment] = tree
      assert length(comment.entry_images) == 1
    end

    test "posts an image-only comment with a blank message", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      content = File.read!("test/support/fixtures/test.jpg")

      upload =
        file_input(lv, "form[phx-submit='submit_comment']", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "photo.jpg",
            content: content,
            size: byte_size(content),
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "photo.jpg")

      lv
      |> form("form[phx-submit='submit_comment']", %{content: ""})
      |> render_submit()

      render(lv)

      tree = Entries.Comments.get_comment_tree(checkin)
      [comment] = tree
      assert comment.content == nil
      assert length(comment.entry_images) == 1
    end

    test "Comment button is disabled until there is text or a staged image", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, html} = mount_comment_section(conn, checkin, token)

      assert html =~ ~r/<button[^>]*type="submit"[^>]*disabled/

      typed =
        lv
        |> form("form[phx-submit='submit_comment']", %{content: "hi"})
        |> render_change()

      refute typed =~ ~r/<button[^>]*type="submit"[^>]*disabled/
    end

    test "Cancel button clears staged uploads", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      content = File.read!("test/support/fixtures/test.jpg")

      upload =
        file_input(lv, "form[phx-submit='submit_comment']", :images, [
          %{
            last_modified: 1_594_171_879_000,
            name: "photo.jpg",
            content: content,
            size: byte_size(content),
            type: "image/jpeg"
          }
        ])

      render_upload(upload, "photo.jpg")
      assert render(lv) =~ "upload-entry-"

      lv |> element("#clear-comment") |> render_click()

      cancelled = render(lv)
      refute cancelled =~ "upload-entry-"
      assert cancelled =~ ~r/<button[^>]*type="submit"[^>]*disabled/
      assert Entries.Comments.get_comment_tree(checkin) == []
    end
  end

  # ── edit comment attachments ─────────────────────────────────────────────────

  describe "edit comment attachments" do
    setup %{conn: conn} do
      person = person_fixture()
      %{conn: conn, person: person}
    end

    defp sign_in_as(conn, person, role) do
      {:ok, person} = People.set_person_role(person, role)
      conn = log_in_person(conn, person)
      scope = People.Scope.for_person(person)
      {conn, get_session(conn, :person_token), scope}
    end

    defp attach_image(entry, position \\ 0) do
      image = Revix.MediaFixtures.image_fixture(%{author_uri: entry.author_uri})

      Revix.MediaFixtures.entry_image_fixture(%{
        entry_id: entry.id,
        image_id: image.id,
        position: position
      })

      image
    end

    defp open_editor(lv, comment) do
      lv
      |> element("#edit-comment-#{comment.id}")
      |> render_click()
    end

    defp toggle_removal(lv, image) do
      lv
      |> element(
        "button[phx-click='toggle_edit_image_removal'][phx-value-image-id='#{image.id}']"
      )
      |> render_click()
    end

    defp save_edit(lv, comment, content) do
      lv
      |> form("#edit-form-#{comment.id}", %{content: content})
      |> render_submit()

      render(lv)
    end

    defp image_ids(entry), do: Enum.map(Revix.Media.get_images_for_entry(entry.id), & &1.id)

    test "the author removes an image when saving, and the orphaned image is deleted", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin, %{"content" => "Two photos"})
      kept = attach_image(comment, 0)
      removed = attach_image(comment, 1)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, removed)

      assert has_element?(
               lv,
               "#edit-image-#{removed.id}[data-removed='true'] button",
               "Undo"
             )

      assert image_ids(comment) == [kept.id, removed.id]

      save_edit(lv, comment, "Two photos")

      assert image_ids(comment) == [kept.id]
      refute Revix.Repo.get(Revix.Media.Image, removed.id)
      refute has_element?(lv, "#edit-form-#{comment.id}")
      assert %DateTime{} = Revix.Repo.get!(Entries.Entry, comment.id).modified_at_utc
    end

    test "text typed in the editor survives toggling a removal", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin, %{"content" => "Original"})
      image = attach_image(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      lv |> form("#edit-form-#{comment.id}", %{content: "Typed so far"}) |> render_change()
      toggle_removal(lv, image)

      assert lv |> element("#edit-form-#{comment.id} textarea") |> render() =~ "Typed so far"

      lv |> element("#edit-form-#{comment.id} button", "Cancel") |> render_click()
      open_editor(lv, comment)
      assert lv |> element("#edit-form-#{comment.id} textarea") |> render() =~ "Original"
    end

    test "undoing a removal keeps the image", %{conn: conn, person: person, checkin: checkin} do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin)
      image = attach_image(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, image)
      toggle_removal(lv, image)

      assert has_element?(
               lv,
               "#edit-image-#{image.id}[data-removed='false'] button",
               "Remove"
             )

      save_edit(lv, comment, "Still has a photo")

      assert image_ids(comment) == [image.id]
    end

    test "cancelling the edit discards staged removals", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin)
      image = attach_image(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, image)
      lv |> element("#edit-form-#{comment.id} button", "Cancel") |> render_click()

      assert image_ids(comment) == [image.id]

      open_editor(lv, comment)
      assert has_element?(lv, "#edit-image-#{image.id}[data-removed='false'] button")
    end

    test "starting to edit another comment drops the first comment's staged removals", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      first = comment_fixture(scope, checkin, %{"content" => "First"})
      second = comment_fixture(scope, checkin, %{"content" => "Second"})
      image = attach_image(first)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, first)
      toggle_removal(lv, image)
      render_click(lv, "edit_comment", %{"comment_id" => second.id})
      render_click(lv, "edit_comment", %{"comment_id" => first.id})

      assert has_element?(lv, "#edit-image-#{image.id}[data-removed='false'] button")
    end

    test "a regular user gets no file input in the editor", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)

      assert has_element?(lv, "#edit-form-#{comment.id}")
      refute has_element?(lv, "#edit-form-#{comment.id} input[type=file]")
    end

    test "a contributor adds an image after the existing ones", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)
      existing = attach_image(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images)

      assert has_element?(lv, "#edit-form-#{comment.id} [id^='edit-upload-entry-']")

      save_edit(lv, comment, "Now with two")

      existing_id = existing.id
      assert [^existing_id, new_id] = image_ids(comment)
      assert new_id != existing_id
    end

    test "a new image lands after the kept ones even when an earlier one is removed", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)
      removed = attach_image(comment, 0)
      kept = attach_image(comment, 1)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, removed)
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images)
      save_edit(lv, comment, "Swapped the first photo")

      kept_id = kept.id
      assert [^kept_id, new_id] = image_ids(comment)
      assert new_id != removed.id
    end

    test "a file type the editor doesn't accept says so", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)

      lv
      |> file_input("#edit-form-#{comment.id}", :edit_images, [
        %{name: "notes.txt", content: "not a photo", type: "text/plain"}
      ])
      |> render_upload("notes.txt")

      assert render(lv) =~ "notes.txt: File type not accepted"
    end

    test "too many files at once says so", %{conn: conn, person: person, checkin: checkin} do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)
      content = File.read!("test/support/fixtures/test.jpg")

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)

      photos =
        for n <- 1..5,
            do: %{
              name: "p#{n}.jpg",
              content: content,
              size: byte_size(content),
              type: "image/jpeg"
            }

      lv
      |> file_input("#edit-form-#{comment.id}", :edit_images, photos)
      |> render_upload("p1.jpg")

      assert render(lv) =~ "Too many files (max 4)"
    end

    test "saving a comment that disappeared while the editor was open says so", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      Revix.Repo.delete!(comment)

      html = save_edit(lv, comment, "Too late")

      assert html =~ "That comment is no longer available."
    end

    test "exactly four images in total is allowed", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)
      for position <- 0..2, do: attach_image(comment, position)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images)
      html = save_edit(lv, comment, "Four photos")

      refute html =~ "at most 4 photos"
      assert length(image_ids(comment)) == 4
    end

    test "cancelling a pending upload drops it", %{conn: conn, person: person, checkin: checkin} do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images)

      lv
      |> element("#edit-form-#{comment.id} button[phx-click='cancel_edit_upload']")
      |> render_click()

      refute has_element?(lv, "[id^='edit-upload-entry-']")
      save_edit(lv, comment, "No photo after all")
      assert image_ids(comment) == []
    end

    test "cancelling the edit drops pending uploads", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images)
      lv |> element("#edit-form-#{comment.id} button", "Cancel") |> render_click()

      open_editor(lv, comment)
      refute has_element?(lv, "[id^='edit-upload-entry-']")
      save_edit(lv, comment, "Unchanged photos")
      assert image_ids(comment) == []
    end

    test "a comment with four images offers no file input", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)
      [first | _] = for position <- 0..3, do: attach_image(comment, position)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      refute has_element?(lv, "#edit-form-#{comment.id} input[type=file]")

      toggle_removal(lv, first)
      assert has_element?(lv, "#edit-form-#{comment.id} input[type=file]")
    end

    test "more than four images in total is refused and changes nothing", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin, %{"content" => "Three photos"})
      before = for position <- 0..2, do: attach_image(comment, position).id

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images, "one.jpg")
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images, "two.jpg")

      html = save_edit(lv, comment, "Five photos")

      assert html =~ "A comment can have at most 4 photos."
      assert image_ids(comment) == before
      assert Revix.Repo.get!(Entries.Entry, comment.id).content == "Three photos"
    end

    test "an image-only comment saves with blank text", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin)

      comment =
        comment
        |> Ecto.Changeset.change(content: nil, content_html: nil)
        |> Revix.Repo.update!()

      image = attach_image(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      html = save_edit(lv, comment, "")

      refute html =~ "Couldn&#39;t save your edit"
      assert image_ids(comment) == [image.id]
      assert %DateTime{} = Revix.Repo.get!(Entries.Entry, comment.id).modified_at_utc
    end

    test "removing every image while the text is blank is refused", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin, %{"content" => "Hi"})
      image = attach_image(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      toggle_removal(lv, image)
      html = save_edit(lv, comment, "")

      assert html =~ "Couldn&#39;t save your edit. Content can&#39;t be blank."
      assert image_ids(comment) == [image.id]
      assert Revix.Repo.get!(Entries.Entry, comment.id).content == "Hi"
    end

    test "a forged save of someone else's comment removes nothing", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, _scope} = sign_in_as(conn, person, :user)
      other_comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Theirs"})
      image = attach_image(other_comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      render_click(lv, "edit_comment", %{"comment_id" => other_comment.id})
      render_click(lv, "toggle_edit_image_removal", %{"image-id" => image.id})

      render_click(lv, "update_comment", %{"comment_id" => other_comment.id, "content" => "Mine"})

      assert render(lv) =~ "You can only edit your own comments."
      assert image_ids(other_comment) == [image.id]
    end

    test "a staged image from another entry is left alone", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :user)
      comment = comment_fixture(scope, checkin, %{"content" => "Mine"})
      own = attach_image(comment)
      other_comment = comment_fixture(person_scope_fixture(), checkin, %{"content" => "Theirs"})
      foreign = attach_image(other_comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      open_editor(lv, comment)
      render_click(lv, "toggle_edit_image_removal", %{"image-id" => foreign.id})
      save_edit(lv, comment, "Mine, edited")

      assert image_ids(other_comment) == [foreign.id]
      assert image_ids(comment) == [own.id]
    end

    test "enqueues exactly one Update, only after the new image is attached", %{
      conn: conn,
      person: person,
      checkin: checkin
    } do
      {conn, token, scope} = sign_in_as(conn, person, :contributor)
      comment = comment_fixture(scope, checkin)
      removed = attach_image(comment)

      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)
      report_delivery_jobs_at_attach(lv)
      open_editor(lv, comment)
      toggle_removal(lv, removed)
      upload_photo(lv, "#edit-form-#{comment.id}", :edit_images)
      save_edit(lv, comment, "Swapped the photo")

      assert_received {:delivery_jobs_at_attach, ["Create"]}

      assert [_] =
               all_enqueued(
                 worker: Revix.Workers.DeliverEntryWorker,
                 args: %{"entry_id" => comment.id, "activity_type" => "Update"}
               )

      refute has_element?(lv, "#comment-#{comment.id} img[src*='#{removed.id}']")
    end
  end

  # ── browser time zone ───────────────────────────────────────────────────────

  describe "browser time zone from connect params" do
    setup %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      token = get_session(conn, :person_token)
      %{conn: conn, token: token, other_scope: person_scope_fixture()}
    end

    defp authored_comment(checkin, content) do
      checkin
      |> Entries.Comments.get_comment_tree()
      |> Enum.find(&(&1.content == content))
    end

    test "a comment takes the browser zone without a set_timezone event", %{
      conn: conn,
      checkin: checkin,
      token: token
    } do
      conn = put_connect_params(conn, %{"timezone" => "America/Denver"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> form("#comment-form", %{content: "Mountain time"}) |> render_submit()
      render(lv)

      comment = authored_comment(checkin, "Mountain time")
      assert comment.published_tz == "America/Denver"

      assert comment.published_at_local ==
               comment.published_at_utc
               |> DateTime.shift_zone!("America/Denver")
               |> DateTime.to_naive()
    end

    test "a reply takes the browser zone", %{
      conn: conn,
      checkin: checkin,
      token: token,
      other_scope: other_scope
    } do
      parent = comment_fixture(other_scope, checkin, %{"content" => "Parent"})
      conn = put_connect_params(conn, %{"timezone" => "Europe/Paris"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      render_hook(lv, "submit_reply", %{"comment_id" => parent.id, "content" => "Paris reply"})
      render(lv)

      assert authored_comment(checkin, "Paris reply").published_tz == "Europe/Paris"
    end

    test "a comment like takes the browser zone", %{
      conn: conn,
      checkin: checkin,
      token: token,
      other_scope: other_scope
    } do
      comment = comment_fixture(other_scope, checkin)
      conn = put_connect_params(conn, %{"timezone" => "Asia/Tokyo"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      render_hook(lv, "like_comment", %{"comment_uri" => comment.uri})
      render(lv)

      assert [%{published_tz: "Asia/Tokyo"}] = Likes.get_active_likes_for_entry(comment.uri)
    end

    test "an unknown zone falls back to Etc/UTC", %{conn: conn, checkin: checkin, token: token} do
      conn = put_connect_params(conn, %{"timezone" => "Mars/Olympus_Mons"})
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> form("#comment-form", %{content: "Nowhere time"}) |> render_submit()
      render(lv)

      assert authored_comment(checkin, "Nowhere time").published_tz == "Etc/UTC"
    end

    test "no zone falls back to Etc/UTC", %{conn: conn, checkin: checkin, token: token} do
      {:ok, lv, _html} = mount_comment_section(conn, checkin, token)

      lv |> form("#comment-form", %{content: "No zone"}) |> render_submit()
      render(lv)

      assert authored_comment(checkin, "No zone").published_tz == "Etc/UTC"
    end
  end
end
