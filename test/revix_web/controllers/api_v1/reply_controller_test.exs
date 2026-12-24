defmodule RevixWeb.ApiV1.ReplyControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions
  import Revix.EntriesFixtures
  import Revix.LikesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.Entries.Entry
  alias Revix.Entries.Notes
  alias Revix.Repo
  alias RevixWeb.CanonicalRoutes

  setup :sign_in_app

  @body %{"content" => "Hello **there**", "published_tz" => "Europe/Paris"}

  defp reply(conn, entry, body \\ @body, keys \\ []) do
    conn =
      conn
      |> recycle(["authorization", "accept"])
      |> put_req_header("content-type", "application/json")

    keys
    |> Enum.reduce(conn, &%{&2 | req_headers: [{"idempotency-key", &1} | &2.req_headers]})
    |> post("/api/v1/entries/#{entry.id}/replies", Jason.encode!(body))
  end

  defp owner do
    {:ok, person} = Revix.People.set_person_role(person_fixture(), :owner)
    person_scope_fixture(person)
  end

  test "replies to a check-in, post or note, from here or elsewhere", %{conn: conn, scope: scope} do
    post = post_fixture()

    for parent <- [
          checkin_fixture(%{place_uri: place_fixture().uri}),
          post,
          comment_fixture(person_scope_fixture(), post),
          remote_note_fixture(%{context: nil})
        ] do
      conn = reply(conn, parent)
      assert reply = json_response(conn, 201)
      assert_operation_response(conn, "createReply")

      assert %{"depth" => 0, "deleted" => false, "images" => []} = reply
      assert %{"like_count" => 0, "liked" => false, "published_tz" => "Europe/Paris"} = reply
      assert reply["in_reply_to_id"] == parent.id
      assert reply["author"]["id"] == scope.person.id
      assert reply["content_html"] =~ "<strong>there</strong>"

      note = Repo.get!(Entry, reply["id"])
      assert note.uri == CanonicalRoutes.note_uri(note.id)
      assert note.url == CanonicalRoutes.note_url(note.id)

      listed =
        conn
        |> recycle(["authorization", "accept"])
        |> get("/api/v1/entries/#{parent.id}/replies")

      assert reply in json_response(listed, 200)["replies"]
    end
  end

  test "refuses blank or long text, and a bad time zone", %{conn: conn, scope: scope} do
    post = post_fixture()
    limit = Notes.note_max_length(scope)

    for {change, details} <- [
          {%{"content" => " "}, %{"content" => ["can't be blank"]}},
          {%{"content" => 5}, %{"content" => ["is invalid"]}},
          {%{"content" => "nul \0"}, %{"content" => ["is invalid"]}},
          {%{"content" => String.duplicate("a", limit + 1)},
           %{"content" => ["should be at most #{limit} character(s)"]}},
          {%{"published_tz" => nil}, %{"published_tz" => ["can't be blank"]}},
          {%{"published_tz" => "Mars/Base"}, %{"published_tz" => ["is not a valid timezone"]}}
        ] do
      # Its own sign-in, so the reply limit doesn't get in the way.
      conn = conn |> app_conn(scope) |> reply(post, Map.merge(@body, change))
      assert json_response(conn, 422) == %{"error" => "invalid", "details" => details}
      assert_operation_response(conn, "createReply")
    end
  end

  test "what the person may not see is not found", %{conn: conn} do
    private = post_fixture(%{visibility: :private})

    for entry <- [private, draft_post_fixture(), %{id: "x"}] do
      conn = reply(conn, entry, %{})
      assert json_response(conn, 404) == %{"error" => "not_found"}
      assert_operation_response(conn, "createReply")
    end
  end

  test "refuses the person's own draft", %{conn: conn, scope: scope} do
    conn = reply(conn, draft_post_fixture(%{author_uri: scope.person.uri}))
    assert json_response(conn, 422) == %{"error" => "not_published"}
    assert_operation_response(conn, "createReply")
  end

  test "the same key posts once, and shows the first reply as it is now", ctx do
    %{conn: conn, scope: scope} = ctx
    post = post_fixture()
    other = post_fixture()

    first = conn |> reply(post, @body, ["key 1"]) |> json_response(201)
    like_fixture(%{object_uri: Repo.get!(Entry, first["id"]).uri})

    again = conn |> reply(other, %{@body | "content" => "Else"}, ["key 1"]) |> json_response(201)
    assert again == %{first | "like_count" => 1}

    assert next = conn |> reply(post, @body, ["key 2"]) |> json_response(201)
    assert next["id"] != first["id"]

    elsewhere = conn |> app_conn(scope) |> reply(post, @body, ["key 1"]) |> json_response(201)
    assert elsewhere["id"] not in [first["id"], next["id"]]
  end

  test "a key is one printable header of up to 255 characters", %{conn: conn, scope: scope} do
    post = post_fixture()

    for keys <- [[""], [String.duplicate("k", 256)], ["é"], ["a", "b"]] do
      conn = reply(conn, post, @body, keys)

      assert json_response(conn, 422) == %{
               "error" => "invalid",
               "details" => %{
                 "idempotency_key" => ["must be 1 to 255 printable ASCII characters"]
               }
             }

      assert_operation_response(conn, "createReply")
    end

    conn = app_conn(conn, scope)

    for key <- ["k", String.duplicate("~", 255)],
        do: assert(conn |> reply(post, @body, [key]) |> json_response(201))
  end

  test "a retry after the parent is gone still shows the first reply", %{conn: conn} do
    parent = remote_note_fixture(%{context: nil})
    first = conn |> reply(parent, @body, ["k"]) |> json_response(201)
    Repo.delete!(parent)

    again = reply(conn, post_fixture(), @body, ["k"])
    assert json_response(again, 201) == %{first | "in_reply_to_id" => nil}
    assert_operation_response(again, "createReply")
  end

  test "has its own, tighter rate limit", %{conn: conn} do
    post = post_fixture()
    for _ <- 1..5, do: conn |> reply(post) |> json_response(201)

    conn = reply(conn, post)
    assert json_response(conn, 429) == %{"error" => "rate_limited"}
    assert_operation_response(conn, "createReply")

    assert conn
           |> recycle(["authorization", "accept"])
           |> get(~p"/api/v1/me")
           |> json_response(200)
  end

  @tag app_scope: "read"
  test "needs the write scope", %{conn: conn} do
    assert %{"error" => "insufficient_scope"} =
             conn |> reply(post_fixture()) |> json_response(403)
  end

  test "the listing says how long a reply may be", %{conn: conn, scope: scope} do
    post = post_fixture()

    length = fn conn ->
      conn |> get("/api/v1/entries/#{post.id}/replies") |> json_response(200)
    end

    assert %{"reply_max_length" => limit} = length.(conn)
    assert limit == Notes.note_max_length(scope)
    assert %{"reply_max_length" => nil} = conn |> app_conn(owner()) |> length.()
  end
end
