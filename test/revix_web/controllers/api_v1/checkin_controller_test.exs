defmodule RevixWeb.ApiV1.CheckinControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions
  import Revix.EntriesFixtures
  import Revix.MediaFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.Entries.Entry
  alias Revix.Repo
  alias Revix.Workers.DeliverEntryWorker

  setup :sign_in_app

  # An hour ago in Denver, within any role's backdating window.
  defp starts_at do
    utc = DateTime.utc_now() |> DateTime.add(-1, :hour) |> DateTime.truncate(:second)
    local = utc |> DateTime.shift_zone!("America/Denver") |> DateTime.to_naive()
    {NaiveDateTime.to_iso8601(local), DateTime.to_iso8601(utc)}
  end

  defp checkin_body(attrs \\ %{}) do
    Map.merge(
      %{
        "place_id" => place_fixture().id,
        "content" => "Coffee",
        "starts_at_local" => elem(starts_at(), 0),
        "starts_tz" => "America/Denver"
      },
      attrs
    )
  end

  defp create(conn, attrs \\ %{}), do: post(conn, ~p"/api/v1/checkins", checkin_body(attrs))

  describe "POST /api/v1/checkins" do
    test "saves a draft with its photo shown inline", %{conn: conn, scope: scope} do
      image = image_fixture(%{author_uri: scope.person.uri, alt: "Cup"})
      place = place_fixture()
      {local, utc} = starts_at()

      conn =
        create(conn, %{
          "place_id" => place.id,
          "starts_at_local" => local,
          "content" => "Coffee\n\n![Cup](attachment:#{image.id})",
          "image_ids" => [image.id]
        })

      assert %{
               "type" => "checkin",
               "draft" => true,
               "visibility" => "public",
               "starts_at_local" => ^local,
               "starts_tz" => "America/Denver",
               "starts_at_utc" => ^utc,
               "published_at_utc" => nil,
               "place" => %{"id" => place_id},
               "images" => [%{"id" => image_id, "alt" => "Cup"}],
               "content_html" => html
             } = json_response(conn, 201)

      assert {place_id, image_id} == {place.id, image.id}
      assert html =~ ~s(<figure><img src="http)
      refute html =~ "attachment:"
      refute_enqueued(worker: DeliverEntryWorker)
      assert_operation_response(conn, "createCheckin")
    end

    test "publishes when asked", %{conn: conn} do
      conn = create(conn, %{"publish" => true})

      assert %{"id" => id, "draft" => false, "published_at_utc" => "2" <> _} =
               json_response(conn, 201)

      assert_enqueued(
        worker: DeliverEntryWorker,
        args: %{"entry_id" => id, "activity_type" => "Create"}
      )
    end

    test "names companions it knows", %{conn: conn} do
      friend =
        person_fixture() |> Ecto.Changeset.change(display_name: "Friend") |> Repo.update!()

      assert %{"companions" => [%{"uri" => uri, "display_name" => "Friend"}]} =
               conn |> create(%{"companion_uris" => [friend.uri]}) |> json_response(201)

      assert uri == friend.uri
    end

    test "explains invalid fields", %{conn: conn} do
      conn = create(conn, %{"starts_tz" => "Mars/Olympus"})

      assert %{"error" => "invalid", "details" => %{"starts_tz" => [_]}} =
               json_response(conn, 422)

      assert_operation_response(conn, "createCheckin")
    end

    test "names a missing reference", %{conn: conn} do
      conn = create(conn, %{"place_id" => "nope"})

      assert json_response(conn, 422) == %{
               "error" => "missing",
               "details" => %{"kind" => "place", "id" => "nope"}
             }
    end

    test "explains bad references", %{conn: conn} do
      assert %{"details" => %{"image_ids" => ["must be an array of IDs"]}} =
               conn |> create(%{"image_ids" => "x"}) |> json_response(422)

      assert %{"details" => %{"tags" => ["must be an array of names"]}} =
               conn |> create(%{"tags" => "x"}) |> json_response(422)

      assert %{"details" => %{"companion_uris" => ["must contain at most 64 IDs"]}} =
               conn
               |> create(%{"companion_uris" => Enum.map(0..64, &"https://x.test/#{&1}")})
               |> json_response(422)
    end

    test "saves once however often it is retried with a key", %{conn: conn} do
      conn = put_req_header(conn, "idempotency-key", "k1")
      first = conn |> create() |> json_response(201)
      again = create(conn, %{"content" => "New"})

      assert json_response(again, 201) == first
      assert_operation_response(again, "createCheckin")
      assert Repo.aggregate(Entry, :count) == 1
    end

    test "refuses an unusable key", %{conn: conn} do
      conn = conn |> put_req_header("idempotency-key", "") |> create()

      assert %{"details" => %{"idempotency_key" => [_]}} = json_response(conn, 422)
    end

    test "tags need a contributor", %{conn: conn} do
      assert json_response(create(conn, %{"tags" => ["Coffee"]}), 403) == %{
               "error" => "forbidden"
             }

      assert Repo.aggregate(Entry, :count) == 0
    end

    @tag app_scope: "read"
    test "needs the write scope", %{conn: conn} do
      assert %{"error" => "insufficient_scope"} = conn |> create() |> json_response(403)
    end
  end

  describe "tags" do
    setup %{scope: scope} do
      {:ok, _} = Revix.People.set_person_role(scope.person, :contributor)
      :ok
    end

    test "are set on create and replaced on update", %{conn: conn} do
      assert %{"id" => id, "tags" => [%{"name" => "Coffee"}]} =
               conn |> create(%{"tags" => ["Coffee"]}) |> json_response(201)

      assert %{"tags" => [%{"name" => "Tea"}]} =
               conn
               |> patch(~p"/api/v1/checkins/#{id}", %{"tags" => ["Tea"]})
               |> json_response(200)
    end

    test "are limited", %{conn: conn} do
      tags = Enum.map(0..64, &"tag#{&1}")

      assert %{"details" => %{"tags" => ["must contain at most 64 names"]}} =
               conn |> create(%{"tags" => tags}) |> json_response(422)
    end
  end

  describe "PATCH /api/v1/checkins/:id" do
    test "edits the person's draft", %{conn: conn} do
      %{"id" => id} = conn |> create() |> json_response(201)

      conn = patch(conn, ~p"/api/v1/checkins/#{id}", %{"content" => "Tea"})

      assert %{"content" => "Tea", "draft" => true} = json_response(conn, 200)
      assert_operation_response(conn, "updateCheckin")
    end

    test "refuses someone else's check-in", %{conn: conn} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})

      conn = patch(conn, ~p"/api/v1/checkins/#{checkin.id}", %{"content" => "Mine now"})

      assert json_response(conn, 403) == %{"error" => "forbidden"}
      assert Repo.get!(Entry, checkin.id).content == checkin.content
      assert_operation_response(conn, "updateCheckin")
    end

    test "an unknown check-in is not found", %{conn: conn} do
      conn = patch(conn, ~p"/api/v1/checkins/nope", %{})
      assert json_response(conn, 404) == %{"error" => "not_found"}
    end
  end

  describe "POST /api/v1/checkins/:id/publish" do
    test "publishes the person's draft", %{conn: conn} do
      %{"id" => id} = conn |> create() |> json_response(201)

      conn = post(conn, ~p"/api/v1/checkins/#{id}/publish")

      assert %{"draft" => false} = json_response(conn, 200)
      assert_operation_response(conn, "publishCheckin")

      conn = post(conn, ~p"/api/v1/checkins/#{id}/publish")
      assert json_response(conn, 409) == %{"error" => "not_draft"}
      assert_operation_response(conn, "publishCheckin")
    end
  end

  describe "GET /api/v1/checkins/drafts" do
    test "the person's draft check-ins", %{conn: conn} do
      %{"id" => id} = conn |> create() |> json_response(201)
      _published = conn |> create(%{"publish" => true}) |> json_response(201)

      _theirs =
        post(app_conn(build_conn(), person_scope_fixture()), ~p"/api/v1/checkins", checkin_body())

      conn = get(conn, ~p"/api/v1/checkins/drafts")

      assert %{"entries" => [%{"id" => ^id}]} = json_response(conn, 200)
      assert_operation_response(conn, "listCheckinDrafts")
    end
  end
end
