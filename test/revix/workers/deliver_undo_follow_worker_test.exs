defmodule Revix.Workers.DeliverUndoFollowWorkerTest do
  use Revix.DataCase, async: true

  alias Revix.Follows.Follow
  alias Revix.Workers.DeliverUndoFollowWorker

  import Revix.PeopleFixtures
  import Revix.FederationFixtures

  setup do
    stub_remote_server()
    :ok
  end

  defp insert_unfollowed(follower_uri, following_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(%{
      uri: "tag:revix,#{Date.utc_today()}:follow:#{id}",
      follower_uri: follower_uri,
      following_uri: following_uri,
      origin: :local
    })
    |> Repo.insert!()
    |> Follow.unfollow_changeset()
    |> Repo.update!()
  end

  defp stub_status(status) do
    Req.Test.stub(:federation, fn
      %{method: "POST"} = conn -> Plug.Conn.send_resp(conn, status, "")
      conn -> Req.Test.json(conn, remote_actor_map())
    end)
  end

  describe "perform/1" do
    test "delivers Undo{Follow} activity and returns :ok" do
      person = person_fixture()
      person = %{person | private_key: private_key_pem()}
      follow = insert_unfollowed(person.uri, remote_actor_uri())

      assert :ok = perform_job(DeliverUndoFollowWorker, %{"follow_id" => follow.id})
    end

    test "names the follow undone, not a later one" do
      test_pid = self()

      Req.Test.stub(:federation, fn
        %{method: "POST"} = conn ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test_pid, {:delivered, Jason.decode!(body)})
          Plug.Conn.send_resp(conn, 202, "")

        conn ->
          Req.Test.json(conn, remote_actor_map())
      end)

      follow = insert_unfollowed(person_fixture().uri, remote_actor_uri())
      args = %{"follow_id" => follow.id, "follow_uri" => "https://revix.example/follows/1"}

      assert :ok = perform_job(DeliverUndoFollowWorker, args)
      assert_received {:delivered, %{"object" => %{"id" => "https://revix.example/follows/1"}}}
    end

    test "is cancelled once the follow is deleted" do
      args = %{"follow_id" => "11111111111", "follow_uri" => "urn:gone"}
      assert {:cancel, :not_found} = perform_job(DeliverUndoFollowWorker, args)
    end

    test "retries for hours, but not when the server refuses" do
      assert %{changes: %{max_attempts: 15}} = DeliverUndoFollowWorker.new(%{})
      stub_status(503)
      follow = insert_unfollowed(person_fixture().uri, remote_actor_uri())

      assert {:error, {:http_error, 503}} =
               perform_job(DeliverUndoFollowWorker, %{
                 "follow_id" => follow.id,
                 "follow_uri" => follow.uri
               })

      stub_status(403)

      assert {:cancel, {:http_error, 403}} =
               perform_job(DeliverUndoFollowWorker, %{
                 "follow_id" => follow.id,
                 "follow_uri" => follow.uri
               })
    end

    # Some servers would end the newer follow.
    test "a retry is cancelled once the person follows again" do
      follow = insert_unfollowed(person_fixture().uri, remote_actor_uri())
      args = %{"follow_id" => follow.id, "follow_uri" => follow.uri}
      assert :ok = perform_job(DeliverUndoFollowWorker, args, attempt: 2)

      follow |> Follow.refollow_changeset() |> Follow.uri_changeset("urn:newer") |> Repo.update!()
      assert :ok = perform_job(DeliverUndoFollowWorker, args)
      assert {:cancel, :superseded} = perform_job(DeliverUndoFollowWorker, args, attempt: 2)
    end

    test "builds an Undo{Follow} activity with correct nested structure" do
      delivered = Agent.start_link(fn -> nil end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, fn _ -> Jason.decode!(body) end)

            conn
            |> Plug.Conn.put_resp_header("content-type", "text/plain")
            |> Plug.Conn.send_resp(202, "")

          "GET" ->
            Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = person_fixture()
      person = %{person | private_key: private_key_pem()}
      follow = insert_unfollowed(person.uri, remote_actor_uri())

      :ok = perform_job(DeliverUndoFollowWorker, %{"follow_id" => follow.id})

      activity = Agent.get(delivered, & &1)
      assert activity["type"] == "Undo"
      assert activity["id"] == follow.uri <> "#undo"
      assert activity["actor"] == follow.follower_uri
      assert activity["object"]["type"] == "Follow"
      assert activity["object"]["id"] == follow.uri
      assert activity["object"]["actor"] == follow.follower_uri
      assert activity["object"]["object"] == follow.following_uri
    end
  end
end
