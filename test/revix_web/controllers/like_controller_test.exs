defmodule RevixWeb.LikeControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PeopleFixtures
  import Revix.LikesFixtures

  alias Revix.ActivityPub
  alias Revix.Likes

  defp get_activity(conn, id) do
    conn
    |> put_req_header("accept", "application/activity+json")
    |> get("/likes/#{id}")
  end

  describe "GET /likes/:id" do
    test "serves a local Like as activity+json, with its own URL as id", %{conn: conn} do
      like = like_fixture()

      conn = get_activity(conn, like.id)

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      assert Jason.decode!(conn.resp_body) ==
               like |> ActivityPub.to_like_activity() |> ActivityPub.contextify()

      assert Jason.decode!(conn.resp_body)["id"] == Revix.URLs.like_uri(like.id)
    end

    test "serves a re-liked entry's Like under its new id only", %{conn: conn} do
      scope = person_scope_fixture()
      object_uri = "https://example.com/entries/again"
      {:ok, like} = Likes.like_entry(scope, object_uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, object_uri)
      {:ok, re_liked} = Likes.like_entry(scope, object_uri, "UTC")

      body = conn |> get_activity(Path.basename(re_liked.like_uri)) |> json_response(200)
      assert body["id"] == re_liked.like_uri
      assert get_activity(conn, like.id).status == 404
    end

    test "returns 410 for a like that was undone", %{conn: conn} do
      scope = person_scope_fixture()
      object_uri = "https://example.com/entries/undone"
      {:ok, like} = Likes.like_entry(scope, object_uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, object_uri)

      assert get_activity(conn, like.id).status == 410
    end

    test "returns 404 for a remote like", %{conn: conn} do
      {:ok, like} =
        Likes.Inbound.upsert_like(%{
          author_uri: "https://remote.example.com/users/alice",
          object_uri: "https://example.com/entries/remote",
          like_uri: "https://remote.example.com/likes/1"
        })

      assert get_activity(conn, like.id).status == 404
    end

    test "returns 404 for an unknown id", %{conn: conn} do
      assert get_activity(conn, "11111111111").status == 404
    end
  end
end
