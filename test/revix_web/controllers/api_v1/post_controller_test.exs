defmodule RevixWeb.ApiV1.PostControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions
  import Revix.EntriesFixtures
  import Revix.PlacesFixtures

  alias Revix.Workers.DeliverEntryWorker

  setup [:sign_in_app, :make_owner]

  defp make_owner(%{scope: scope} = context) do
    {:ok, _} = Revix.People.set_person_role(scope.person, context[:role] || :owner)
    :ok
  end

  defp create(conn, attrs \\ %{}),
    do: post(conn, ~p"/api/v1/posts", Map.merge(%{"name" => "Title", "content" => "Body"}, attrs))

  describe "POST /api/v1/posts" do
    test "saves a draft at its places", %{conn: conn} do
      place = place_fixture()

      conn = create(conn, %{"place_ids" => [place.id]})

      assert %{
               "type" => "post",
               "draft" => true,
               "name" => "Title",
               "content_html" => "<p>Body</p>",
               "places" => [%{"id" => place_id}]
             } = json_response(conn, 201)

      assert place_id == place.id
      refute_enqueued(worker: DeliverEntryWorker)
      assert_operation_response(conn, "createPost")
    end

    test "publishes in the given zone", %{conn: conn} do
      conn = create(conn, %{"publish" => true, "published_tz" => "Europe/Paris"})

      assert %{"id" => id, "draft" => false, "published_tz" => "Europe/Paris"} =
               json_response(conn, 201)

      assert_enqueued(
        worker: DeliverEntryWorker,
        args: %{"entry_id" => id, "activity_type" => "Create"}
      )
    end

    @tag role: :contributor
    test "is for the owner only", %{conn: conn} do
      conn = create(conn)

      assert json_response(conn, 403) == %{"error" => "forbidden"}
      assert_operation_response(conn, "createPost")
    end

    test "saves once however often it is retried with a key", %{conn: conn} do
      conn = put_req_header(conn, "idempotency-key", "k1")
      first = conn |> create() |> json_response(201)
      again = create(conn, %{"content" => "New"})

      assert json_response(again, 201) == first
      assert_operation_response(again, "createPost")
    end

    test "refuses an unusable key", %{conn: conn} do
      conn = conn |> put_req_header("idempotency-key", "") |> create()

      assert %{"details" => %{"idempotency_key" => [_]}} = json_response(conn, 422)
    end

    test "publishing needs a zone", %{conn: conn} do
      assert %{"details" => %{"published_tz" => [_]}} =
               conn |> create(%{"publish" => true}) |> json_response(422)
    end
  end

  describe "PATCH /api/v1/posts/:id" do
    test "edits the person's draft", %{conn: conn} do
      %{"id" => id} = conn |> create() |> json_response(201)

      conn = patch(conn, ~p"/api/v1/posts/#{id}", %{"name" => "Better"})

      assert %{"name" => "Better"} = json_response(conn, 200)
      assert_operation_response(conn, "updatePost")
    end

    test "replaces tags but not the zone", %{conn: conn} do
      %{"id" => id} = conn |> create() |> json_response(201)

      assert %{"tags" => [%{"name" => "Walks"}], "published_tz" => nil} =
               conn
               |> patch(~p"/api/v1/posts/#{id}", %{"tags" => ["Walks"], "published_tz" => "UTC"})
               |> json_response(200)
    end

    test "refuses someone else's post", %{conn: conn} do
      post = post_fixture()
      assert json_response(patch(conn, ~p"/api/v1/posts/#{post.id}", %{}), 403)
    end
  end

  describe "POST /api/v1/posts/:id/publish" do
    test "publishes the person's draft in the given zone", %{conn: conn} do
      %{"id" => id} = conn |> create() |> json_response(201)

      conn = post(conn, ~p"/api/v1/posts/#{id}/publish", %{"published_tz" => "Asia/Tokyo"})

      assert %{"draft" => false, "published_tz" => "Asia/Tokyo"} = json_response(conn, 200)
      assert_operation_response(conn, "publishPost")
    end

    test "needs a zone", %{conn: conn} do
      %{"id" => id} = conn |> create() |> json_response(201)

      conn = post(conn, ~p"/api/v1/posts/#{id}/publish", %{})

      assert json_response(conn, 422) == %{
               "error" => "invalid",
               "details" => %{"published_tz" => ["can't be blank"]}
             }

      assert_operation_response(conn, "publishPost")
    end
  end

  describe "GET /api/v1/posts/drafts" do
    test "the person's draft posts", %{conn: conn, scope: scope} do
      draft = draft_post_fixture(%{author_uri: scope.person.uri})
      _published = post_fixture(%{author_uri: scope.person.uri})

      conn = get(conn, ~p"/api/v1/posts/drafts")

      assert %{"entries" => [%{"id" => id}]} = json_response(conn, 200)
      assert id == draft.id
      assert_operation_response(conn, "listPostDrafts")
    end
  end
end
