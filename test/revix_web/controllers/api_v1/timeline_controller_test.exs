defmodule RevixWeb.ApiV1.TimelineControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions
  import Revix.EntriesFixtures
  import Revix.FollowsFixtures
  import Revix.LikesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.QueryCounter

  @at ~U[2026-12-01 12:00:00Z]

  setup :sign_in_app

  defp timeline(conn, query \\ ""),
    do: conn |> get("/api/v1/timeline" <> query) |> json_response(200)

  test "shows entries with their author, counts and place", %{conn: conn, scope: scope} do
    friend = person_fixture()
    follow_fixture(scope.person.uri, friend.uri)

    checkin =
      checkin_fixture(%{
        author_uri: friend.uri,
        place_uri: place_fixture().uri,
        published_at_utc: @at
      })

    comment_fixture(scope, checkin)
    like_fixture(%{author_uri: scope.person.uri, object_uri: checkin.uri})
    like_fixture(%{object_uri: checkin.uri})
    mine = post_fixture(%{author_uri: scope.person.uri, published_at_utc: DateTime.add(@at, 1)})
    post_fixture()

    conn = get(conn, ~p"/api/v1/timeline")

    assert %{"entries" => [first, second], "next_cursor" => nil} = json_response(conn, 200)
    assert_operation_response(conn, "getTimeline")

    assert %{"type" => "post", "like_count" => 0, "liked" => false, "reply_count" => 0} = first
    assert {first["id"], first["author"]["id"]} == {mine.id, scope.person.id}

    assert %{"type" => "checkin", "like_count" => 2, "liked" => true, "reply_count" => 1} = second
    assert {second["id"], second["author"]["id"]} == {checkin.id, friend.id}
    assert %{"name" => _} = second["place"]
  end

  test "shows remote notes whose author and place aren't here", %{conn: conn, scope: scope} do
    note = remote_note_fixture()
    checkin = checkin_fixture(%{author_uri: note.author_uri, origin: :remote})
    follow_fixture(scope.person.uri, note.author_uri)

    conn = get(conn, ~p"/api/v1/timeline")
    assert_operation_response(conn, "getTimeline")

    entries = Map.new(json_response(conn, 200)["entries"], &{&1["id"], &1})

    assert %{
             "type" => "note",
             "author" => nil,
             "content" => nil,
             "content_html" => "<p>Hello from afar</p>",
             "places" => [],
             "draft" => false
           } = entries[note.id]

    assert %{"type" => "checkin", "author" => nil, "place" => nil} = entries[checkin.id]
  end

  test "pages through every entry once, ties included", %{conn: conn, scope: scope} do
    for _ <- 1..5, do: post_fixture(%{author_uri: scope.person.uri, published_at_utc: @at})
    all = timeline(conn)["entries"]
    assert length(all) == 5

    assert %{"entries" => first, "next_cursor" => c1} = timeline(conn, "?limit=2")
    assert %{"entries" => second, "next_cursor" => c2} = timeline(conn, "?limit=2&cursor=#{c1}")
    assert %{"entries" => third, "next_cursor" => nil} = timeline(conn, "?limit=2&cursor=#{c2}")

    assert first ++ second ++ third == all
    assert Enum.map([first, second, third], &length/1) == [2, 2, 1]
  end

  test "refuses a cursor it didn't issue", %{conn: conn} do
    conn = get(conn, ~p"/api/v1/timeline?cursor=nope")

    assert %{"error" => "invalid", "details" => %{"cursor" => [_]}} = json_response(conn, 422)
    assert_operation_response(conn, "getTimeline")
  end

  test "takes as many queries for five entries as for one", %{conn: conn, scope: scope} do
    add = fn ->
      checkin =
        checkin_fixture(%{author_uri: scope.person.uri, place_uri: place_fixture().uri})

      comment_fixture(person_scope_fixture(), checkin)
      like_fixture(%{object_uri: checkin.uri})
      note = remote_note_fixture(%{author_uri: person_fixture().uri})
      follow_fixture(scope.person.uri, note.author_uri)
    end

    add.()
    # The first request may warm caches.
    timeline(conn)
    one = count_queries(fn -> timeline(conn) end)
    for _ <- 1..4, do: add.()

    assert count_queries(fn -> assert length(timeline(conn)["entries"]) == 10 end) == one
  end

  @tag app_scope: "write"
  test "needs the read scope", %{conn: conn} do
    assert %{"error" => "insufficient_scope"} =
             conn |> get(~p"/api/v1/timeline") |> json_response(403)
  end
end
