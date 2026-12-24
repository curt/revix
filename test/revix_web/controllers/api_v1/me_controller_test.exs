defmodule RevixWeb.ApiV1.MeControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions
  import Revix.EntriesFixtures
  import Revix.PlacesFixtures

  describe "GET /api/v1/me" do
    setup :sign_in_app

    test "is the token's person", %{conn: conn, scope: scope} do
      conn = get(conn, ~p"/api/v1/me")

      assert %{"id" => id, "uri" => uri, "role" => "user", "avatar_url" => "http" <> _} =
               json_response(conn, 200)

      assert {id, uri} == {scope.person.id, scope.person.uri}
      assert_operation_response(conn, "getMe")
    end

    test "shows the role", %{conn: conn, scope: scope} do
      Revix.People.set_person_role(scope.person, :owner)
      assert %{"role" => "owner"} = conn |> get(~p"/api/v1/me") |> json_response(200)
    end

    @tag app_scope: "write"
    test "needs the read scope", %{conn: conn} do
      for path <- ~w(/api/v1/me /api/v1/me/entries /api/v1/checkins/drafts /api/v1/posts/drafts) do
        assert %{"error" => "insufficient_scope"} = conn |> get(path) |> json_response(403)
      end

      assert %{"error" => "insufficient_scope"} =
               conn |> get("/api/v1/places/nearby?lat=0&lon=0") |> json_response(403)
    end

    test "needs a token" do
      conn = build_conn() |> get(~p"/api/v1/me")

      assert json_response(conn, 401) == %{"error" => "invalid_token"}
      assert_operation_response(conn, "getMe")
    end
  end

  describe "GET /api/v1/me/entries" do
    setup :sign_in_app

    test "the person's published entries, newest first", %{conn: conn, scope: scope} do
      uri = scope.person.uri
      checkin = checkin_fixture(%{author_uri: uri, place_uri: place_fixture().uri})

      post =
        post_fixture(%{
          author_uri: uri,
          published_at_utc: DateTime.add(checkin.published_at_utc, 60, :second)
        })

      Revix.LikesFixtures.like_fixture(%{object_uri: checkin.uri})
      comment_fixture(scope, checkin)
      _draft = draft_post_fixture(%{author_uri: uri})
      _theirs = post_fixture()

      conn = get(conn, ~p"/api/v1/me/entries")

      assert %{
               "entries" => [
                 %{"id" => first} = newest,
                 %{"id" => second, "place" => %{}} = oldest
               ]
             } =
               json_response(conn, 200)

      assert newest["author"]["id"] == scope.person.id
      assert %{"like_count" => 0, "liked" => false, "reply_count" => 0} = newest
      assert %{"like_count" => 1, "liked" => false, "reply_count" => 1} = oldest

      assert [first, second] == [post.id, checkin.id]
      assert_operation_response(conn, "listMyEntries")
    end

    test "takes a limit from 1 to 100", %{conn: conn, scope: scope} do
      for _ <- 1..2, do: post_fixture(%{author_uri: scope.person.uri})

      assert %{"entries" => [_]} =
               conn |> get(~p"/api/v1/me/entries?limit=1") |> json_response(200)

      assert %{"entries" => [_, _]} =
               conn |> get(~p"/api/v1/me/entries?limit=0") |> json_response(200)

      assert %{"entries" => [_, _]} =
               conn |> get(~p"/api/v1/me/entries?limit=x") |> json_response(200)

      assert %{"entries" => [_, _]} =
               conn |> get(~p"/api/v1/me/entries?limit=1x") |> json_response(200)

      assert %{"entries" => [_, _]} =
               conn |> get(~p"/api/v1/me/entries?limit=101") |> json_response(200)
    end

    test "lists 50 without a limit", %{conn: conn, scope: scope} do
      for _ <- 1..51, do: post_fixture(%{author_uri: scope.person.uri})

      assert %{"entries" => entries} = conn |> get(~p"/api/v1/me/entries") |> json_response(200)
      assert length(entries) == 50
    end
  end
end
