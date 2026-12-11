defmodule RevixWeb.PersonCollectionControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.PlacesFixtures

  alias Revix.Follows.Follow
  alias Revix.Repo

  setup do
    %{person: person_fixture()}
  end

  for action <- ~w[followers following liked] do
    describe "GET /people/:id/#{action}" do
      test "returns empty OrderedCollection for existing person", %{conn: conn, person: person} do
        conn = get(conn, "/people/#{person.id}/#{unquote(action)}?_format=activity")
        response = json_response(conn, 200)

        assert response["type"] == "OrderedCollection"
        assert response["totalItems"] == 0
        assert response["orderedItems"] == []

        assert response["@context"] == [
                 "https://www.w3.org/ns/activitystreams",
                 %{"schema" => "https://schema.org/", "sameAs" => "schema:sameAs"}
               ]

        assert response["id"] =~ "/people/#{person.id}/#{unquote(action)}"
      end

      test "returns 404 for unknown person", %{conn: conn} do
        nonexistent_id = Revix.Ecto.Base58Id.autogenerate()

        conn = get(conn, "/people/#{nonexistent_id}/#{unquote(action)}?_format=activity")

        assert conn.status == 404
        assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
      end

      test "returns 404 for malformed id", %{conn: conn} do
        conn = get(conn, "/people/not-valid-id/#{unquote(action)}?_format=activity")

        assert conn.status == 404
        assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
      end
    end
  end

  describe "GET /people/:id/followers with real data" do
    test "returns accepted followers", %{conn: conn, person: person} do
      remote_uri = "https://remote.example.com/users/alice"
      id = Revix.Ecto.Base58Id.autogenerate()

      Repo.insert!(%Follow{
        id: id,
        uri: "https://remote.example.com/follows/#{id}",
        follower_uri: remote_uri,
        following_uri: person.uri,
        origin: :remote,
        accepted_at: DateTime.utc_now(:second)
      })

      conn = get(conn, "/people/#{person.id}/followers?_format=activity")
      response = json_response(conn, 200)

      assert response["totalItems"] == 1
      assert remote_uri in response["orderedItems"]
    end

    test "excludes pending followers", %{conn: conn, person: person} do
      remote_uri = "https://remote.example.com/users/bob"
      id = Revix.Ecto.Base58Id.autogenerate()

      Repo.insert!(%Follow{
        id: id,
        uri: "https://remote.example.com/follows/#{id}",
        follower_uri: remote_uri,
        following_uri: person.uri,
        origin: :remote
      })

      conn = get(conn, "/people/#{person.id}/followers?_format=activity")
      response = json_response(conn, 200)

      assert response["totalItems"] == 0
    end
  end

  describe "GET /people/:id/following with real data" do
    test "returns people being followed", %{conn: conn, person: person} do
      target_uri = "https://remote.example.com/users/carol"
      id = Revix.Ecto.Base58Id.autogenerate()

      Repo.insert!(%Follow{
        id: id,
        uri: "tag:revix,#{Date.utc_today()}:follow:#{id}",
        follower_uri: person.uri,
        following_uri: target_uri,
        origin: :local
      })

      conn = get(conn, "/people/#{person.id}/following?_format=activity")
      response = json_response(conn, 200)

      assert response["totalItems"] == 1
      assert target_uri in response["orderedItems"]
    end

    test "excludes unfollowed entries", %{conn: conn, person: person} do
      target_uri = "https://remote.example.com/users/dave"
      id = Revix.Ecto.Base58Id.autogenerate()

      Repo.insert!(%Follow{
        id: id,
        uri: "tag:revix,#{Date.utc_today()}:follow:#{id}",
        follower_uri: person.uri,
        following_uri: target_uri,
        origin: :local,
        unfollowed_at: DateTime.utc_now(:second)
      })

      conn = get(conn, "/people/#{person.id}/following?_format=activity")
      response = json_response(conn, 200)

      assert response["totalItems"] == 0
    end
  end

  describe "GET /people/:id/outbox" do
    test "returns empty outbox for person with no entries", %{conn: conn, person: person} do
      conn = get(conn, "/people/#{person.id}/outbox?_format=activity")
      response = json_response(conn, 200)

      assert response["type"] == "OrderedCollection"
      assert response["totalItems"] == 0
      assert response["orderedItems"] == []

      assert response["@context"] == [
               "https://www.w3.org/ns/activitystreams",
               %{"schema" => "https://schema.org/", "sameAs" => "schema:sameAs"}
             ]

      assert response["id"] =~ "/people/#{person.id}/outbox"
    end

    test "includes recent checkins and posts wrapped in Create activities", %{
      conn: conn,
      person: person
    } do
      place = place_fixture()
      checkin = checkin_fixture(%{author_uri: person.uri, place_uri: place.uri})
      post = post_fixture(%{author_uri: person.uri})

      conn = get(conn, "/people/#{person.id}/outbox?_format=activity")
      response = json_response(conn, 200)

      assert response["totalItems"] == 2
      activity_types = Enum.map(response["orderedItems"], & &1["type"])
      assert Enum.all?(activity_types, &(&1 == "Create"))

      object_ids = Enum.map(response["orderedItems"], & &1["object"]["id"])
      assert checkin.uri in object_ids
      assert post.uri in object_ids

      actors = Enum.map(response["orderedItems"], & &1["actor"])
      assert Enum.all?(actors, &(&1 == person.uri))

      to_fields = Enum.map(response["orderedItems"], & &1["to"])
      assert Enum.all?(to_fields, &(&1 == ["https://www.w3.org/ns/activitystreams#Public"]))

      cc_fields = Enum.map(response["orderedItems"], & &1["cc"])
      assert Enum.all?(cc_fields, &(&1 == [person.uri <> "/followers"]))

      object_to = Enum.map(response["orderedItems"], & &1["object"]["to"])
      assert Enum.all?(object_to, &(&1 == ["https://www.w3.org/ns/activitystreams#Public"]))

      object_cc = Enum.map(response["orderedItems"], & &1["object"]["cc"])
      assert Enum.all?(object_cc, &(&1 == [person.uri <> "/followers"]))
    end

    test "does not include other people's entries", %{conn: conn, person: person} do
      other = person_fixture()
      place = place_fixture()
      checkin_fixture(%{author_uri: other.uri, place_uri: place.uri})

      conn = get(conn, "/people/#{person.id}/outbox?_format=activity")
      response = json_response(conn, 200)

      assert response["totalItems"] == 0
    end

    test "returns 404 for unknown person", %{conn: conn} do
      nonexistent_id = Revix.Ecto.Base58Id.autogenerate()

      conn = get(conn, "/people/#{nonexistent_id}/outbox?_format=activity")

      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end

    test "returns 404 for malformed id", %{conn: conn} do
      conn = get(conn, "/people/not-valid-id/outbox?_format=activity")

      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end

    test "lists only public entries", %{conn: conn, person: person} do
      public = post_fixture(%{author_uri: person.uri})

      for v <- [:instance, :followers, :private],
          do: post_fixture(%{author_uri: person.uri, visibility: v})

      response = conn |> get("/people/#{person.id}/outbox?_format=activity") |> json_response(200)

      assert response["totalItems"] == 1
      assert [%{"object" => %{"id" => id}}] = response["orderedItems"]
      assert id == public.uri
    end
  end

  describe "collection ids" do
    for action <- ~w[followers following liked outbox] do
      test "#{action} id uses the configured host, not one the client sends", %{
        conn: conn,
        person: person
      } do
        body =
          %{conn | host: "evil.example"}
          |> put_req_header("x-forwarded-host", "evil.example")
          |> get("/people/#{person.id}/#{unquote(action)}?_format=activity")
          |> json_response(200)

        assert String.starts_with?(
                 body["id"],
                 RevixWeb.Endpoint.url() <> "/people/#{person.id}/#{unquote(action)}"
               )
      end
    end
  end
end
