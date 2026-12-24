defmodule RevixWeb.ApiV1.EntryControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions
  import Revix.EntriesFixtures
  import Revix.FollowsFixtures
  import Revix.LikesFixtures
  import Revix.MediaFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.QueryCounter

  alias Revix.Entries
  alias Revix.People.Person
  alias Revix.Repo

  setup :sign_in_app

  defp read(conn, entry, rest \\ ""), do: get(conn, "/api/v1/entries/#{entry.id}#{rest}")

  defp remote_person(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()
    uri = "https://remote.example/users/#{id}"

    %Person{id: id, origin: :remote, uri: uri, url: uri, email: "#{id}@remote.example"}
    |> Ecto.Changeset.change(attrs)
    |> Repo.insert!()
  end

  describe "every /entries/:id route" do
    test "answers 404 for what the viewer may not see", %{conn: conn, scope: scope} do
      private = post_fixture(%{visibility: :private})
      followers = checkin_fixture(%{visibility: :followers})
      follow_fixture(scope.person.uri, followers.author_uri, %{accepted_at: nil})
      {:ok, deleted} = Entries.tombstone_entry(post_fixture(%{author_uri: scope.person.uri}))

      hidden = [
        private,
        followers,
        comment_fixture(person_scope_fixture(), private),
        draft_post_fixture(),
        deleted,
        %{id: "11111111111"},
        %{id: "x"}
      ]

      for entry <- hidden,
          {rest, operation} <- [
            {"", "getEntry"},
            {"/replies", "listReplies"},
            {"/likes", "listLikes"}
          ] do
        conn = read(conn, entry, rest)
        assert json_response(conn, 404) == %{"error" => "not_found"}
        assert_operation_response(conn, operation)
      end
    end

    test "answers for what only the viewer may see", %{conn: conn, scope: scope} do
      private = post_fixture(%{author_uri: scope.person.uri, visibility: :private})

      for rest <- ["", "/replies", "/likes"] do
        assert conn |> read(private, rest) |> json_response(200)
      end
    end

    @tag app_scope: "write"
    test "needs the read scope", %{conn: conn} do
      post = post_fixture()

      for rest <- ["", "/replies", "/likes"] do
        assert %{"error" => "insufficient_scope"} =
                 conn |> read(post, rest) |> json_response(403)
      end
    end
  end

  describe "GET /api/v1/entries/:id" do
    test "shows a check-in", %{conn: conn, scope: scope} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment_fixture(scope, checkin)
      like_fixture(%{author_uri: scope.person.uri, object_uri: checkin.uri})

      conn = read(conn, checkin)

      assert %{"type" => "checkin", "like_count" => 1, "liked" => true, "reply_count" => 1} =
               body = json_response(conn, 200)

      assert {body["id"], body["place"]["id"]} == {checkin.id, place.id}
      assert body["author"]["uri"] == checkin.author_uri
      assert body["draft"] == false
      assert_operation_response(conn, "getEntry")
    end

    test "shows your draft", %{conn: conn, scope: scope} do
      draft = draft_post_fixture(%{author_uri: scope.person.uri})

      assert %{"draft" => true, "type" => "post"} = conn |> read(draft) |> json_response(200)
    end

    test "shows a remote note as sanitized, by an author with only a URI", %{conn: conn} do
      author = remote_person()
      uri = "https://remote.example/notes/#{author.id}"

      {:ok, note} =
        Entries.Inbound.create_inbound_note(%{
          uri: uri,
          url: uri,
          author_uri: author.uri,
          content_html: ~s|<p onclick="x()">Hi<script>alert(1)</script></p>|,
          in_reply_to_uri: nil,
          context: nil,
          published_at_utc: ~U[2026-12-01 12:00:00Z]
        })

      conn = read(conn, note)
      body = json_response(conn, 200)
      assert_operation_response(conn, "getEntry")

      assert %{"type" => "note", "places" => [], "draft" => false} = body
      assert body["content_html"] == note.content_html
      refute body["content_html"] =~ "onclick"
      refute body["content_html"] =~ "<script"
      assert %{"display_name" => nil, "username" => nil, "avatar_url" => avatar} = body["author"]
      assert avatar =~ "/identicon/#{author.id}"
    end

    test "a remote reply with no date is not a draft", %{conn: conn} do
      reply =
        remote_note_fixture(%{
          in_reply_to_uri: post_fixture().uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      assert %{"draft" => false, "published_at_utc" => nil} =
               conn |> read(reply) |> json_response(200)
    end
  end

  describe "GET /api/v1/entries/:id/replies" do
    test "is the conversation in reading order", %{conn: conn, scope: scope} do
      post = post_fixture()
      other = person_scope_fixture()
      reply = comment_fixture(other, post)
      nested = reply_fixture(scope, reply)
      like_fixture(%{author_uri: scope.person.uri, object_uri: reply.uri})
      like_fixture(%{object_uri: reply.uri})
      image = image_fixture()
      entry_image_fixture(%{entry_id: nested.id, image_id: image.id})

      conn = read(conn, post, "/replies")
      assert %{"replies" => [first, second]} = json_response(conn, 200)
      assert_operation_response(conn, "listReplies")

      assert first["author"]["id"] == other.person.id
      assert second["author"]["id"] == scope.person.id

      assert Map.drop(first, ["author"]) == %{
               "id" => reply.id,
               "in_reply_to_id" => post.id,
               "depth" => 0,
               "deleted" => false,
               "content_html" => reply.content_html,
               "published_at_utc" => DateTime.to_iso8601(reply.published_at_utc),
               "published_at_local" => NaiveDateTime.to_iso8601(reply.published_at_local),
               "published_tz" => "UTC",
               "images" => [],
               "like_count" => 2,
               "liked" => true
             }

      assert %{"depth" => 1, "like_count" => 0, "liked" => false} = second
      assert {second["id"], second["in_reply_to_id"]} == {nested.id, reply.id}
      assert [%{"id" => image_id}] = second["images"]
      assert image_id == image.id
    end

    test "shows a reply's inline photo as a figure", %{conn: conn, scope: scope} do
      post = post_fixture()
      image = image_fixture()
      content = "![Sunset](attachment:#{image.id})"
      reply = comment_fixture(scope, post, %{"content" => content})
      entry_image_fixture(%{entry_id: reply.id, image_id: image.id})

      assert %{"replies" => [%{"content_html" => html}]} =
               conn |> read(post, "/replies") |> json_response(200)

      assert html =~ "<figure>"
      refute html =~ "attachment:"
    end

    test "keeps a deleted reply's place, but nothing of what it held", %{conn: conn} do
      post = post_fixture()
      author = person_scope_fixture()
      gone = comment_fixture(author, post, %{"content" => "regrettable"})
      entry_image_fixture(%{entry_id: gone.id, image_id: image_fixture().id})
      like_fixture(%{object_uri: gone.uri})
      kept = reply_fixture(author, gone)

      # Straight to the row: tombstoning also detaches images.
      gone |> Entries.Entry.tombstone_changeset() |> Repo.update!()

      conn = read(conn, post, "/replies")
      assert_operation_response(conn, "listReplies")

      assert %{"replies" => [deleted, reply]} = json_response(conn, 200)

      assert deleted == %{
               "id" => gone.id,
               "in_reply_to_id" => post.id,
               "depth" => 0,
               "deleted" => true,
               "author" => nil,
               "content_html" => nil,
               "published_at_utc" => nil,
               "published_at_local" => nil,
               "published_tz" => nil,
               "images" => [],
               "like_count" => 0,
               "liked" => false
             }

      assert %{"deleted" => false, "depth" => 1} = reply
      assert {reply["id"], reply["in_reply_to_id"]} == {kept.id, gone.id}
    end

    test "matches the entry's reply count, but for deleted ones", %{conn: conn, scope: scope} do
      post = post_fixture()
      first = comment_fixture(scope, post)
      {:ok, _} = scope |> reply_fixture(first) |> Entries.tombstone_entry()
      remote_note_fixture(%{in_reply_to_uri: first.uri, author_uri: "https://remote.example/x"})

      for {entry, live} <- [{post, 2}, {first, 1}] do
        assert %{"reply_count" => ^live} = conn |> read(entry) |> json_response(200)
        %{"replies" => replies} = conn |> read(entry, "/replies") |> json_response(200)
        assert Enum.count(replies, &(not &1["deleted"])) == live
      end
    end

    test "shows a reply whose author and parent aren't here", %{conn: conn} do
      post = post_fixture()

      remote_note_fixture(%{
        context: post.context,
        in_reply_to_uri: "https://elsewhere.example/missing"
      })

      conn = read(conn, post, "/replies")
      assert_operation_response(conn, "listReplies")

      assert %{"replies" => [%{"author" => nil, "in_reply_to_id" => nil, "deleted" => false}]} =
               json_response(conn, 200)
    end

    test "takes as many queries for five replies as for one", %{conn: conn} do
      post = post_fixture()

      add = fn ->
        like_fixture(%{object_uri: comment_fixture(person_scope_fixture(), post).uri})
      end

      add.()
      read(conn, post, "/replies")
      one = count_queries(fn -> read(conn, post, "/replies") end)
      for _ <- 1..4, do: add.()

      assert count_queries(fn -> read(conn, post, "/replies") end) == one
    end
  end

  describe "GET /api/v1/entries/:id/likes" do
    test "pages through the people who like it, latest first", %{conn: conn} do
      post = post_fixture()

      [first, second, third] =
        for n <- 1..3 do
          person = person_fixture()
          like = like_fixture(%{author_uri: person.uri, object_uri: post.uri})

          like
          |> Ecto.Changeset.change(published_at_utc: DateTime.add(~U[2026-12-01 12:00:00Z], n))
          |> Repo.update!()

          person.id
        end

      conn1 = read(conn, post, "/likes?limit=2")
      assert %{"people" => page1, "next_cursor" => cursor} = json_response(conn1, 200)
      assert_operation_response(conn1, "listLikes")
      assert Enum.map(page1, & &1["id"]) == [third, second]

      assert %{"people" => [%{"id" => last}], "next_cursor" => nil} =
               conn |> read(post, "/likes?limit=2&cursor=#{cursor}") |> json_response(200)

      assert last == first
    end

    test "refuses a cursor it didn't issue", %{conn: conn} do
      conn = read(conn, post_fixture(), "/likes?cursor=nope")

      assert %{"details" => %{"cursor" => [_]}} = json_response(conn, 422)
      assert_operation_response(conn, "listLikes")
    end
  end
end
