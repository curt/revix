defmodule RevixWeb.AcceptControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PeopleFixtures

  alias Revix.ActivityPub
  alias Revix.Follows.Follow
  alias Revix.Repo

  defp insert_inbound_follow(attrs) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(
      Map.merge(
        %{
          uri: "https://remote.example.com/follows/#{id}",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: person_fixture().uri,
          origin: :remote
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp get_activity(conn, id) do
    conn
    |> put_req_header("accept", "application/activity+json")
    |> get("/accepts/#{id}")
  end

  describe "GET /accepts/:id" do
    test "serves the Accept of an accepted inbound follow, with its own URL as id", %{conn: conn} do
      follow = insert_inbound_follow(%{accepted_at: DateTime.utc_now(:second)})

      conn = get_activity(conn, follow.id)

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      assert Jason.decode!(conn.resp_body) ==
               follow |> ActivityPub.to_accept_follow_activity() |> ActivityPub.contextify()

      assert Jason.decode!(conn.resp_body)["id"] == Revix.URLs.accept_uri(follow.id)
    end

    test "returns 404 for an inbound follow not yet accepted", %{conn: conn} do
      follow = insert_inbound_follow(%{})

      assert get_activity(conn, follow.id).status == 404
    end

    test "returns 404 for an unknown id", %{conn: conn} do
      assert get_activity(conn, "11111111111").status == 404
    end
  end
end
