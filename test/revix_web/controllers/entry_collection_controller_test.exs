defmodule RevixWeb.EntryCollectionControllerTest do
  use RevixWeb.ConnCase

  import Revix.EntriesFixtures
  import Revix.LikesFixtures
  import Revix.PeopleFixtures

  describe "GET /entries/:id/likes" do
    test "returns an OrderedCollection with like_uri items", %{conn: conn} do
      checkin = checkin_fixture()
      like = like_fixture(%{object_uri: checkin.uri})

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/#{checkin.id}/likes?_format=activity")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "OrderedCollection"
      assert body["totalItems"] == 1
      assert body["orderedItems"] == [like.like_uri]
    end

    test "returns empty OrderedCollection when entry has no likes", %{conn: conn} do
      checkin = checkin_fixture()

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/#{checkin.id}/likes?_format=activity")

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "OrderedCollection"
      assert body["totalItems"] == 0
      assert body["orderedItems"] == []
    end

    test "returns 404 for unknown entry id", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/aaaaaaaaaaa/likes?_format=activity")

      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end

    test "returns 404 for malformed entry id", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/not-valid-id/likes?_format=activity")

      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end
  end

  describe "GET /entries/:id/replies" do
    test "returns an OrderedCollection with reply URIs", %{conn: conn} do
      scope = person_scope_fixture()
      checkin = checkin_fixture()
      comment = comment_fixture(scope, checkin)

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/#{checkin.id}/replies?_format=activity")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "OrderedCollection"
      assert body["totalItems"] == 1
      assert body["orderedItems"] == [comment.uri]
    end

    test "leaves out tombstoned replies", %{conn: conn} do
      scope = person_scope_fixture()
      checkin = checkin_fixture()
      kept = comment_fixture(scope, checkin)
      {:ok, _} = Revix.Entries.tombstone_entry(comment_fixture(scope, checkin))

      body =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/#{checkin.id}/replies?_format=activity")
        |> json_response(200)

      assert body["totalItems"] == 1
      assert body["orderedItems"] == [kept.uri]
    end

    test "returns empty OrderedCollection when entry has no replies", %{conn: conn} do
      checkin = checkin_fixture()

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/#{checkin.id}/replies?_format=activity")

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "OrderedCollection"
      assert body["totalItems"] == 0
      assert body["orderedItems"] == []
    end

    test "returns 404 for unknown entry id", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/aaaaaaaaaaa/replies?_format=activity")

      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end

    test "returns 404 for malformed entry id", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/entries/not-valid-id/replies?_format=activity")

      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end
  end

  describe "collections for drafts" do
    test "likes and replies are not found for a draft", %{conn: conn} do
      draft = draft_post_fixture(%{author_uri: person_fixture().uri})
      conn = put_req_header(conn, "accept", "application/activity+json")

      assert get(conn, "/entries/#{draft.id}/likes?_format=activity").status == 404
      assert get(conn, "/entries/#{draft.id}/replies?_format=activity").status == 404
    end
  end

  describe "collections for non-public entries" do
    test "are not found for a private post or a reply under it", %{conn: conn} do
      post = post_fixture(%{visibility: :private})
      comment = comment_fixture(person_scope_fixture(), post)
      conn = put_req_header(conn, "accept", "application/activity+json")

      assert get(conn, "/entries/#{post.id}/replies?_format=activity").status == 404
      assert get(conn, "/entries/#{comment.id}/likes?_format=activity").status == 404
    end
  end

  describe "collection ids" do
    for action <- ~w[likes replies] do
      test "#{action} id uses the configured host, not one the client sends", %{conn: conn} do
        checkin = checkin_fixture()

        body =
          %{conn | host: "evil.example"}
          |> put_req_header("x-forwarded-host", "evil.example")
          |> get("/entries/#{checkin.id}/#{unquote(action)}?_format=activity")
          |> json_response(200)

        assert String.starts_with?(
                 body["id"],
                 RevixWeb.Endpoint.url() <> "/entries/#{checkin.id}/#{unquote(action)}"
               )
      end
    end
  end
end
