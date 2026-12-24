defmodule RevixWeb.ApiV1.LikeControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions
  import Revix.EntriesFixtures
  import Revix.LikesFixtures
  import Revix.PeopleFixtures

  alias Revix.Entries
  alias Revix.Likes
  alias Revix.Workers.{DeliverLikeWorker, DeliverUndoLikeWorker}

  setup :sign_in_app

  @zone %{"published_tz" => "Europe/Paris"}

  defp like(conn, entry, body \\ @zone) do
    conn
    |> recycle(["authorization", "accept"])
    |> put_req_header("content-type", "application/json")
    |> put("/api/v1/entries/#{entry.id}/like", Jason.encode!(body))
  end

  defp unlike(conn, entry),
    do: conn |> recycle(["authorization", "accept"]) |> delete("/api/v1/entries/#{entry.id}/like")

  defp jobs(worker), do: length(all_enqueued(worker: worker))

  test "likes and unlikes, each once", %{conn: conn, scope: scope} do
    post = post_fixture()
    uri = post.uri
    like_fixture(%{object_uri: post.uri})
    me = scope.person.uri
    before = jobs(DeliverLikeWorker)
    Phoenix.PubSub.subscribe(Revix.PubSub, "context:#{post.context}")

    for _ <- 1..2 do
      conn = like(conn, post)
      assert json_response(conn, 200) == %{"liked" => true, "like_count" => 2}
      assert_operation_response(conn, "likeEntry")
    end

    assert_received {:entry_liked, ^uri, ^me}
    refute_received {:entry_liked, _, _}
    assert jobs(DeliverLikeWorker) == before + 1
    assert %{published_tz: "Europe/Paris"} = Likes.get_active_like(me, uri)

    for _ <- 1..2 do
      conn = unlike(conn, post)
      assert json_response(conn, 200) == %{"liked" => false, "like_count" => 1}
      assert_operation_response(conn, "unlikeEntry")
    end

    assert_received {:entry_unliked, ^uri, ^me}
    refute_received {:entry_unliked, _, _}
    assert jobs(DeliverUndoLikeWorker) == 1
  end

  test "a liked reply updates its conversation's page", %{conn: conn} do
    post = post_fixture()

    stray =
      remote_note_fixture(%{in_reply_to_uri: post.uri, context: "https://remote.example/c/1"})

    top = remote_note_fixture(%{context: nil})

    for {entry, thread} <- [{stray, post.context}, {top, top.uri}] do
      uri = entry.uri
      Phoenix.PubSub.subscribe(Revix.PubSub, "context:#{thread}")
      assert conn |> like(entry) |> json_response(200)
      assert_received {:entry_liked, ^uri, _}
      assert conn |> unlike(entry) |> json_response(200)
      assert_received {:entry_unliked, ^uri, _}
    end
  end

  test "your own entry can't be liked, but unliking it is harmless", %{conn: conn, scope: scope} do
    for own <- [
          post_fixture(%{author_uri: scope.person.uri}),
          draft_post_fixture(%{author_uri: scope.person.uri})
        ] do
      refused = like(conn, own)
      assert json_response(refused, 422) == %{"error" => "self_like"}
      assert_operation_response(refused, "likeEntry")

      assert conn |> unlike(own) |> json_response(200) == %{"liked" => false, "like_count" => 0}
    end
  end

  test "needs a known time zone", %{conn: conn} do
    post = post_fixture()

    for {body, message} <- [
          {%{}, "can't be blank"},
          {%{"published_tz" => ""}, "can't be blank"},
          {%{"published_tz" => "Mars/Base"}, "is not a valid timezone"},
          {%{"published_tz" => 5}, "is not a valid timezone"}
        ] do
      conn = like(conn, post, body)

      assert json_response(conn, 422) == %{
               "error" => "invalid",
               "details" => %{"published_tz" => [message]}
             }

      assert_operation_response(conn, "likeEntry")
    end

    assert Likes.count_active_likes(post.uri) == 0
  end

  test "what the person may not see is not found", %{conn: conn, scope: scope} do
    private = post_fixture(%{visibility: :private})
    {:ok, deleted} = Entries.tombstone_entry(post_fixture())
    like_fixture(%{object_uri: private.uri, author_uri: scope.person.uri})

    for entry <- [
          private,
          comment_fixture(person_scope_fixture(), private),
          draft_post_fixture(),
          deleted,
          %{id: "x"}
        ] do
      for {conn, operation} <- [
            {like(conn, entry, %{}), "likeEntry"},
            {unlike(conn, entry), "unlikeEntry"}
          ] do
        assert json_response(conn, 404) == %{"error" => "not_found"}
        assert_operation_response(conn, operation)
      end
    end

    assert Likes.liked_by?(scope.person.uri, private.uri)
  end

  @tag app_scope: "read"
  test "needs the write scope", %{conn: conn} do
    post = post_fixture()

    for conn <- [like(conn, post), unlike(conn, post)],
        do: assert(%{"error" => "insufficient_scope"} = json_response(conn, 403))
  end
end
