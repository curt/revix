defmodule RevixWeb.FollowControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PeopleFixtures

  alias Revix.ActivityPub
  alias Revix.Follows.Follow
  alias Revix.Repo

  defp insert_follow(attrs) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(
      Map.merge(
        %{
          uri: Revix.URLs.follow_uri(id),
          follower_uri: person_fixture().uri,
          following_uri: "https://remote.example.com/users/alice",
          origin: :local
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp get_activity(conn, id) do
    conn
    |> put_req_header("accept", "application/activity+json")
    |> get("/follows/#{id}")
  end

  describe "GET /follows/:id" do
    test "serves a local Follow as activity+json, with its own URL as id", %{conn: conn} do
      follow = insert_follow(%{})

      conn = get_activity(conn, follow.id)

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      assert Jason.decode!(conn.resp_body) ==
               follow |> ActivityPub.to_follow_activity() |> ActivityPub.contextify()

      assert Jason.decode!(conn.resp_body)["id"] == Revix.URLs.follow_uri(follow.id)
    end

    test "serves a follow at a URI token that differs from its row id", %{conn: conn} do
      follow = insert_follow(%{uri: Revix.URLs.follow_uri("ToKen111111")})

      conn = get_activity(conn, "ToKen111111")

      assert conn.status == 200
      assert Jason.decode!(conn.resp_body)["id"] == follow.uri
      assert get_activity(build_conn(), follow.id).status == 404
    end

    test "returns 410 for a follow that was undone", %{conn: conn} do
      follow = insert_follow(%{}) |> Follow.unfollow_changeset() |> Repo.update!()

      assert get_activity(conn, follow.id).status == 410
    end

    test "returns 404 for a remote follow", %{conn: conn} do
      follow = insert_follow(%{origin: :remote, uri: "https://remote.example.com/f/1"})

      assert get_activity(conn, follow.id).status == 404
    end

    test "returns 404 for an unknown id", %{conn: conn} do
      assert get_activity(conn, "11111111111").status == 404
    end
  end
end
