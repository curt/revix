defmodule RevixWeb.NoteControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures

  alias Revix.People.Scope

  describe "GET /notes/:id signed in" do
    setup :register_and_log_in_person

    test "renders the conversation focused on the note", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", name: "Test Cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      scope = person_scope_fixture()
      first = comment_fixture(scope, checkin, %{"content" => "First reply"})
      focus = reply_fixture(scope, first, %{"content" => "Focused reply"})
      child = reply_fixture(scope, focus, %{"content" => "Child reply"})

      conn = get(conn, ~p"/notes/#{focus.id}")
      html = html_response(conn, 200)

      assert html =~ ~s(id="conversation-root")
      assert html =~ "Test Cafe"
      assert html =~ ~s(id="note-#{first.id}")
      assert html =~ ~s(id="note-#{focus.id}")
      assert html =~ "data-focused-note"
      assert html =~ ~s(id="note-#{child.id}")
      assert html =~ "Focused reply"
    end

    test "titles the page after the reply's author", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      author = Revix.People.Scope.for_person(named_person("Robin"))
      note = comment_fixture(author, checkin)

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ ~r{<title[^>]*>\s*Reply by Robin}
    end

    test "renders a reply on a post", %{conn: conn} do
      post = post_fixture()
      note = comment_fixture(person_scope_fixture(), post, %{"content" => "On a post"})

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ ~s(id="note-#{note.id}")
      assert html =~ "On a post"
    end

    test "returns 404 for a reply on someone else's draft", %{conn: conn} do
      draft = draft_post_fixture()
      note = draft_comment_fixture(person_scope_fixture(), draft)

      assert get(conn, ~p"/notes/#{note.id}").status == 404
    end

    test "renders a reply on your own draft", %{conn: conn, person: person} do
      draft = draft_post_fixture(%{author_uri: person.uri})
      note = draft_comment_fixture(person_scope_fixture(), draft, %{"content" => "Draft note"})

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ "Draft note"
    end
  end

  describe "GET /notes/:id signed out" do
    test "shows the sign-in gate, without the reply's author or text", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      author = Revix.People.Scope.for_person(named_person("Secret Sam"))
      note = comment_fixture(author, checkin, %{"content" => "Hidden words"})

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ ~s(id="note-gate")
      assert html =~ "Sign in to read this conversation"
      refute html =~ "Hidden words"
      refute html =~ "Secret Sam"
      refute html =~ "data-focused-note"
    end

    test "links sign-in back to the reply", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      note = comment_fixture(person_scope_fixture(), checkin)

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      return_to = URI.encode_www_form("/notes/#{note.id}")
      assert html =~ ~s(href="/people/signin?return_to=#{return_to}")

      assert [{"a", attrs, _}] =
               html
               |> LazyHTML.from_document()
               |> LazyHTML.query("#note-gate-sign-in")
               |> LazyHTML.to_tree()

      assert {"rel", "nofollow"} in attrs
    end

    test "shows a one-line header for a local entry", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe"})
      root_author = named_person("Root Ruth")
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: root_author.uri})
      note = comment_fixture(person_scope_fixture(), checkin)

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ ~s(id="note-gate-root")
      assert html =~ "Root Ruth"
      assert html =~ "Test Cafe"
    end

    test "shows nothing of a remote entry", %{conn: conn} do
      root = remote_post_fixture()
      note = comment_fixture(person_scope_fixture(), root, %{"content" => "Hidden words"})

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ ~s(id="note-gate")
      refute html =~ ~s(id="note-gate-root")
      refute html =~ "Remote secret title"
      refute html =~ root.url
      refute html =~ "Hidden words"
    end

    test "shows nothing of a remote reply", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      note = remote_note("secret", checkin.uri)

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ ~s(id="note-gate")
      refute html =~ "remote.example.com"
      refute html =~ ">secret<"
    end

    test "returns 404 for a reply on a draft", %{conn: conn} do
      note = draft_comment_fixture(person_scope_fixture(), draft_post_fixture())

      assert get(conn, ~p"/notes/#{note.id}").status == 404
    end

    test "returns 404 for nonexistent note", %{conn: conn} do
      conn = get(conn, ~p"/notes/11111111111")
      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
    end

    test "returns 404 for malformed note id", %{conn: conn} do
      conn = get(conn, "/notes/not-valid-id")
      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
    end

    test "sets x-robots-tag to noindex, follow", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      note = comment_fixture(person_scope_fixture(), checkin)

      conn = get(conn, ~p"/notes/#{note.id}")
      assert get_resp_header(conn, "x-robots-tag") == ["noindex, follow"]
    end

    test "shows only the gate for a top-level remote note", %{conn: conn} do
      orphan = remote_note("orphan", nil)

      html = conn |> get(~p"/notes/#{orphan.id}") |> html_response(200)

      assert html =~ ~s(id="note-gate")
      refute html =~ "remote.example.com"
      refute html =~ ">orphan<"
    end

    test "shows only the gate for a remote checkin", %{conn: conn} do
      checkin = remote_checkin_fixture()

      html = conn |> get(~p"/notes/#{checkin.id}") |> html_response(200)

      assert html =~ ~s(id="note-gate")
      refute html =~ "Remote Diner"
      refute html =~ "remote.example.com"
    end

    test "returns 404 for a local checkin", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      assert get(conn, ~p"/notes/#{checkin.id}").status == 404
    end
  end

  describe "GET /notes/:id signed in, remote roots" do
    setup :register_and_log_in_person

    test "renders a top-level remote note as the focus with no root line", %{conn: conn} do
      note = remote_note("toplevel", nil)
      reply = comment_fixture(person_scope_fixture(), note, %{"content" => "Local answer"})

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html =~ ~s(id="note-#{note.id}")
      assert html =~ "data-focused-note"
      assert html =~ "toplevel"

      doc = LazyHTML.from_document(html)
      body = LazyHTML.query(doc, "#note-#{note.id} .note-content")
      assert LazyHTML.text(body) =~ "toplevel"
      refute html =~ ~s(id="conversation-root")
      assert html =~ ~s(id="note-#{reply.id}")
      assert html =~ "Local answer"
    end

    test "links a reply's root line to the remote root's local page", %{conn: conn} do
      root = remote_note("rootnote", nil)
      reply = comment_fixture(person_scope_fixture(), root, %{"content" => "Under it"})

      html = conn |> get(~p"/notes/#{reply.id}") |> html_response(200)

      assert html =~ ~s(id="conversation-root")
      assert html =~ ~s(href="/notes/#{root.id}")
      refute html =~ ~s(href="#{root.url}" class)
    end

    test "renders a remote checkin with its place", %{conn: conn} do
      checkin = remote_checkin_fixture()

      html = conn |> get(~p"/notes/#{checkin.id}") |> html_response(200)

      assert html =~ ~s(id="note-#{checkin.id}")
      assert html =~ "data-focused-note"
      assert html =~ "Remote Diner"
      assert html =~ "Pancakes"
      refute html =~ ~s(id="conversation-root")
    end
  end

  defp remote_checkin_fixture do
    {:ok, place} =
      Revix.Places.upsert_remote_place(%{
        uri: "https://remote.example.com/places/diner",
        name: "Remote Diner",
        latitude: 40.0,
        longitude: -105.0,
        url: "https://remote.example.com/places/diner"
      })

    {:ok, checkin} =
      Revix.Entries.Inbound.create_inbound_checkin(%{
        uri: "https://remote.example.com/checkins/c1",
        url: "https://remote.example.com/checkins/c1",
        author_uri: "https://remote.example.com/users/alice",
        content_html: "Pancakes",
        place_uri: place.uri,
        starts_at_utc: ~U[2024-01-01 09:00:00Z],
        published_at_utc: ~U[2024-01-01 10:00:00Z]
      })

    checkin
  end

  defp remote_note(slug, in_reply_to) do
    {:ok, note} =
      Revix.Entries.Inbound.create_inbound_note(%{
        uri: "https://remote.example.com/notes/#{slug}",
        url: "https://remote.example.com/notes/#{slug}",
        author_uri: "https://remote.example.com/users/alice",
        content_html: slug,
        in_reply_to_uri: in_reply_to,
        context: nil,
        published_at_utc: ~U[2024-01-01 10:00:00Z]
      })

    note
  end

  defp named_person(name) do
    person_fixture() |> Ecto.Changeset.change(display_name: name) |> Revix.Repo.update!()
  end

  defp remote_post_fixture do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Revix.Entries.Entry{}
    |> Ecto.Changeset.change(%{
      id: id,
      type: :post,
      origin: :remote,
      name: "Remote secret title",
      uri: "https://remote.example.com/posts/#{id}",
      url: "https://remote.example.com/@bob/#{id}",
      author_uri: "https://remote.example.com/users/bob",
      context: "https://remote.example.com/contexts/#{id}",
      published_at_utc: ~U[2024-01-01 09:00:00Z],
      published_at_local: ~N[2024-01-01 09:00:00],
      published_tz: "Etc/UTC"
    })
    |> Revix.Repo.insert!()
  end

  describe "refetching a remote note" do
    setup :register_and_log_in_person

    defp make_owner(person), do: {:ok, _} = Revix.People.set_person_role(person, :owner)

    defp refetch_buttons(conn, note) do
      conn
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s(a[href="/notes/#{note.id}/refetch"][data-method="post"]))
      |> Enum.to_list()
    end

    defp stub_original(content) do
      Req.Test.stub(:federation, fn conn ->
        case conn.request_path do
          "/users/alice" ->
            Req.Test.json(conn, Revix.FederationFixtures.remote_actor_map())

          "/users/alice/avatar.png" ->
            Plug.Conn.send_resp(conn, 404, "")

          "/notes/" <> slug ->
            Req.Test.json(conn, %{
              "id" => "https://remote.example.com/notes/#{slug}",
              "type" => "Note",
              "attributedTo" => "https://remote.example.com/users/alice",
              "content" => content,
              "to" => ["https://www.w3.org/ns/activitystreams#Public"]
            })
        end
      end)
    end

    test "the owner sees a Refetch button on a remote note", %{conn: conn, person: person} do
      make_owner(person)
      note = remote_note("refetchable", nil)

      assert [button] = conn |> get(~p"/notes/#{note.id}") |> refetch_buttons(note)

      assert LazyHTML.text(button) =~ "Refetch"
      assert LazyHTML.attribute(button, "data-confirm") != [nil]
    end

    test "shows the likes imported from a remote note's collection", %{conn: conn} do
      note = remote_note("liked", nil)
      bob = "https://remote.example.com/users/bob"

      Req.Test.stub(:federation, fn conn ->
        case conn.request_path do
          "/users/bob" ->
            Req.Test.json(conn, Revix.FederationFixtures.remote_actor_map(bob))

          "/notes/liked/likes" ->
            Req.Test.json(conn, %{
              "id" => "#{note.uri}/likes",
              "type" => "OrderedCollection",
              "orderedItems" => ["https://remote.example.com/likes/1"]
            })

          "/likes/1" ->
            Req.Test.json(conn, %{
              "id" => "https://remote.example.com/likes/1",
              "type" => "Like",
              "actor" => bob,
              "object" => note.uri
            })

          _avatar ->
            Plug.Conn.send_resp(conn, 404, "")
        end
      end)

      perform_job(
        Revix.Workers.ImportRemoteLikesWorker,
        %{
          "entry_uri" => note.uri,
          "likes" => "#{note.uri}/likes"
        }
      )

      html = conn |> get(~p"/notes/#{note.id}") |> html_response(200)

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query("#like-#{note.id} [data-like-count]")
             |> LazyHTML.text() == "1"
    end

    test "someone who isn't the owner sees no Refetch button", %{conn: conn} do
      note = remote_note("refetchable", nil)

      assert conn |> get(~p"/notes/#{note.id}") |> refetch_buttons(note) == []
    end

    test "the owner sees no Refetch button on a local note", %{conn: conn, person: person} do
      make_owner(person)
      note = comment_fixture(person_scope_fixture(), checkin_fixture())

      assert conn |> get(~p"/notes/#{note.id}") |> refetch_buttons(note) == []
    end

    test "the owner refetches a remote note from its original", %{conn: conn, person: person} do
      make_owner(person)
      note = remote_note("refetchable", nil)
      stub_original("<p>Edited at the source</p>")

      conn = post(conn, ~p"/notes/#{note.id}/refetch")

      assert redirected_to(conn) == ~p"/notes/#{note.id}"
      assert conn.assigns.flash["info"] == "Updated from the original."
      assert Revix.Repo.reload!(note).content_html == "<p>Edited at the source</p>"
    end

    test "opens the new entry when the original now has another id", %{
      conn: conn,
      person: person
    } do
      make_owner(person)
      note = remote_note("refetchable", nil)
      moved = "https://remote.example.com/notes/moved"

      Req.Test.stub(:federation, fn conn ->
        case conn.request_path do
          "/users/alice" ->
            Req.Test.json(conn, Revix.FederationFixtures.remote_actor_map())

          "/notes/" <> _slug ->
            Req.Test.json(conn, %{
              "id" => moved,
              "type" => "Note",
              "attributedTo" => "https://remote.example.com/users/alice",
              "content" => "<p>Moved</p>",
              "to" => ["https://www.w3.org/ns/activitystreams#Public"]
            })

          _avatar ->
            Plug.Conn.send_resp(conn, 404, "")
        end
      end)

      conn = post(conn, ~p"/notes/#{note.id}/refetch")

      {:ok, new_entry} = Revix.Entries.get_entry_by_uri(moved)
      assert redirected_to(conn) == ~p"/notes/#{new_entry.id}"

      assert conn.assigns.flash["info"] ==
               "The original has moved; it's saved here under its new address."
    end

    test "a failed refetch keeps the note and says why", %{conn: conn, person: person} do
      make_owner(person)
      note = remote_note("refetchable", nil)
      Req.Test.stub(:federation, &Plug.Conn.send_resp(&1, 410, ""))

      conn = post(conn, ~p"/notes/#{note.id}/refetch")

      assert redirected_to(conn) == ~p"/notes/#{note.id}"

      assert conn.assigns.flash["error"] ==
               RevixWeb.RemoteFetchLive.error_message({:http_error, 410})

      assert Revix.Repo.reload!(note).content_html == "refetchable"
    end

    test "only the owner may refetch", %{conn: conn} do
      note = remote_note("refetchable", nil)
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)

      conn = post(conn, ~p"/notes/#{note.id}/refetch")

      assert conn.halted
      assert conn.assigns.flash["error"] =~ "permission"
    end

    test "a local note is not refetched", %{conn: conn, person: person} do
      make_owner(person)
      note = comment_fixture(person_scope_fixture(), checkin_fixture())
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)

      assert conn |> post(~p"/notes/#{note.id}/refetch") |> response(404)
    end

    test "an unknown note is not found", %{conn: conn, person: person} do
      make_owner(person)
      assert conn |> post(~p"/notes/nope0000000/refetch") |> response(404)
    end
  end

  describe "GET /notes/:id with a broken reply chain" do
    test "returns 404 for a note that replies to itself", %{conn: conn} do
      note = remote_note("loop", "https://remote.example.com/notes/loop")

      assert get(conn, ~p"/notes/#{note.id}").status == 404
    end

    test "returns 404 for two notes that reply to each other", %{conn: conn} do
      a = remote_note("a", "https://remote.example.com/notes/b")
      remote_note("b", "https://remote.example.com/notes/a")

      assert get(conn, ~p"/notes/#{a.id}").status == 404
    end

    test "follows a chain of 50 replies to its checkin", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture(%{slug: "deep"}).uri})
      leaf = reply_chain(checkin.uri, 50)

      conn = log_in_person(conn, person_fixture())

      assert conn |> get(~p"/notes/#{leaf.id}") |> html_response(200) =~ ~s(id="note-#{leaf.id}")
    end

    test "still shows a note whose parent entry is missing (root walk hits an error)", %{
      conn: conn
    } do
      note = remote_note("orphan", "https://remote.example.com/notes/does-not-exist")

      assert get(conn, ~p"/notes/#{note.id}").status == 200
    end

    test "gives up on a chain longer than 50 replies", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture(%{slug: "deeper"}).uri})
      leaf = reply_chain(checkin.uri, 51)

      assert get(conn, ~p"/notes/#{leaf.id}").status == 404
    end

    # Builds `length` notes, each replying to the one before, starting at `root_uri`.
    defp reply_chain(root_uri, length) do
      Enum.reduce(1..length, {root_uri, nil}, fn n, {parent_uri, _} ->
        note = remote_note("chain-#{System.unique_integer([:positive])}-#{n}", parent_uri)
        {note.uri, note}
      end)
      |> elem(1)
    end
  end

  describe "GET /notes/:id activity format" do
    test "returns 404 for a reply too deep to know its root", %{conn: conn} do
      author = person_scope_fixture()

      for {depth, status} <- [{50, 200}, {51, 404}] do
        leaf = Revix.EntriesFixtures.deep_reply_fixture(author, post_fixture(), depth)
        assert get(conn, "/notes/#{leaf.id}?_format=activity").status == status
      end
    end

    test "returns 404 for a remote note rather than re-serving it", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      note = remote_note("someone-elses", checkin.uri)

      assert get(conn, "/notes/#{note.id}?_format=activity").status == 404
    end

    test "returns ActivityStreams Note for a comment", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin, %{"content" => "Nice place!"})

      conn = get(conn, "/notes/#{comment.id}?_format=activity")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "Note"
      assert body["id"] == comment.uri
      assert body["url"] == comment.url
      assert body["attributedTo"] == comment.author_uri
      assert body["inReplyTo"] == checkin.uri
      assert body["context"] == checkin.context
      assert body["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
      refute Map.has_key?(body, "tag")

      assert body["@context"] == [
               "https://www.w3.org/ns/activitystreams",
               %{"schema" => "https://schema.org/", "sameAs" => "schema:sameAs"}
             ]
    end

    test "cc's and mentions the author of a remote entry it replies to", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      parent = remote_note("theirs", checkin.uri)
      reply = comment_fixture(person_scope_fixture(), parent)

      body = conn |> get("/notes/#{reply.id}?_format=activity") |> Map.get(:resp_body)
      body = Jason.decode!(body)

      assert parent.author_uri in body["cc"]
      assert [%{"type" => "Mention", "href" => href}] = body["tag"]
      assert href == parent.author_uri
    end

    test "includes inReplyTo pointing to parent note for a reply", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin)
      reply = reply_fixture(scope, comment)

      conn = get(conn, "/notes/#{reply.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      assert body["inReplyTo"] == comment.uri
      assert body["context"] == checkin.context
    end

    test "includes content when comment has text", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin, %{"content" => "Great spot!"})

      conn = get(conn, "/notes/#{comment.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      assert body["content"] =~ "Great spot!"
      assert body["mediaType"] == "text/html"
    end

    test "omits attachment key when comment has no images", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin)

      conn = get(conn, "/notes/#{comment.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      refute Map.has_key?(body, "attachment")
    end

    test "returns a Tombstone ActivityStreams object for a tombstoned comment", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin, %{"content" => "Nice place!"})
      {:ok, _} = Revix.Entries.tombstone_entry(comment)

      conn = get(conn, "/notes/#{comment.id}?_format=activity")

      assert conn.status == 410
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "Tombstone"
      assert body["id"] == comment.uri
      assert body["formerType"] == "Note"
      assert body["deleted"]
    end
  end

  describe "GET /notes/:id activity format under a draft" do
    setup do
      author = person_fixture()
      draft = draft_post_fixture(%{author_uri: author.uri})
      %{author: author, comment: draft_comment_fixture(Scope.for_person(author), draft)}
    end

    test "returns 404 to everyone but the draft's author", %{conn: conn, comment: comment} do
      path = "/notes/#{comment.id}?_format=activity"

      assert get(conn, path).status == 404
      assert conn |> log_in_person(person_fixture()) |> get(path) |> Map.get(:status) == 404
    end

    test "still serves the draft's author", %{conn: conn, author: author, comment: comment} do
      conn = conn |> log_in_person(author) |> get("/notes/#{comment.id}?_format=activity")

      assert Jason.decode!(conn.resp_body)["id"] == comment.uri
    end

    test "returns 404 to everyone once the draft is deleted", %{conn: conn, author: author} do
      comment = draft_comment_fixture(Scope.for_person(author), deleted_draft_fixture())
      path = "/notes/#{comment.id}?_format=activity"

      assert get(conn, path).status == 404
      assert conn |> log_in_person(author) |> get(path) |> Map.get(:status) == 404
    end

    test "serves a reply to an erased comment as its post is served", %{conn: conn} do
      scope = person_scope_fixture()
      reader = log_in_person(conn, person_fixture())

      for {visibility, status} <- [public: 200, private: 404] do
        post = post_fixture(%{visibility: visibility})
        reply = draft_comment_fixture(scope, erased_comment_fixture(scope, post))

        assert get(conn, "/notes/#{reply.id}?_format=activity").status == status
        assert get(reader, ~p"/notes/#{reply.id}").status == status
      end
    end

    test "serves a reply whose remote parent is gone", %{conn: conn} do
      parent = undated_remote_note_fixture()
      reply = comment_fixture(person_scope_fixture(), parent)
      Revix.Repo.delete!(parent)

      conn = get(conn, "/notes/#{reply.id}?_format=activity")

      assert Jason.decode!(conn.resp_body)["id"] == reply.uri
    end

    test "serves a reply to a remote note that never said when it was published", %{conn: conn} do
      parent = undated_remote_note_fixture()
      reply = comment_fixture(person_scope_fixture(), parent)

      conn = get(conn, "/notes/#{reply.id}?_format=activity")

      assert Jason.decode!(conn.resp_body)["id"] == reply.uri
    end
  end

  describe "GET /notes/:id root post visibility" do
    test "returns 404 to anonymous for a comment on a non-public post" do
      author = person_fixture()
      post = post_fixture(%{author_uri: author.uri, visibility: :private})
      comment = comment_fixture(person_scope_fixture(author), post)

      conn = get(build_conn(), ~p"/notes/#{comment.id}")
      assert conn.status == 404

      conn =
        build_conn()
        |> put_req_header("accept", "application/activity+json")
        |> get(~p"/notes/#{comment.id}")

      assert conn.status == 404
    end

    test "returns 404 to a signed-in non-follower for a comment on a followers-only post" do
      author = person_fixture()
      viewer = person_fixture()
      post = post_fixture(%{author_uri: author.uri, visibility: :followers})
      comment = comment_fixture(person_scope_fixture(author), post)

      conn =
        build_conn()
        |> log_in_person(viewer)
        |> put_req_header("accept", "application/activity+json")
        |> get(~p"/notes/#{comment.id}")

      assert conn.status == 404
    end

    test "returns the note to a follower for a comment on a followers-only post" do
      author = person_fixture()
      follower = person_fixture()
      {:ok, _} = Revix.Follows.follow(Scope.for_person(follower), author.uri)
      post = post_fixture(%{author_uri: author.uri, visibility: :followers})
      comment = comment_fixture(person_scope_fixture(author), post)

      conn =
        build_conn()
        |> log_in_person(follower)
        |> put_req_header("accept", "application/activity+json")
        |> get(~p"/notes/#{comment.id}")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      followers = RevixWeb.CanonicalRoutes.person_followers_url(author.id)
      body = Jason.decode!(conn.resp_body)
      assert {body["to"], body["cc"]} == {[followers], []}
    end
  end
end
