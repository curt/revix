defmodule Revix.Workers.DeliverAcceptFollowWorkerTest do
  use Revix.DataCase, async: true

  alias Revix.Follows.Follow
  alias Revix.Workers.DeliverAcceptFollowWorker

  import Revix.PeopleFixtures
  import Revix.FederationFixtures

  setup do
    stub_remote_server()
    :ok
  end

  defp insert_accepted_follow(follower_uri, following_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(%{
      uri: "tag:revix,#{Date.utc_today()}:follow:#{id}",
      follower_uri: follower_uri,
      following_uri: following_uri,
      origin: :remote,
      accepted_at: DateTime.utc_now(:second)
    })
    |> Repo.insert!()
  end

  defp capture_delivery do
    test_pid = self()

    Req.Test.stub(:federation, fn
      %{method: "POST"} = conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:delivered, Jason.decode!(body)})
        Plug.Conn.send_resp(conn, 202, "")

      conn ->
        Req.Test.json(conn, remote_actor_map())
    end)
  end

  defp stub_status(status) do
    Req.Test.stub(:federation, fn
      %{method: "POST"} = conn -> Plug.Conn.send_resp(conn, status, "")
      conn -> Req.Test.json(conn, remote_actor_map())
    end)
  end

  describe "perform/1" do
    test "delivers Accept{Follow} to the follower's inbox and returns :ok" do
      person = person_fixture()
      person = %{person | private_key: private_key_pem()}
      follow = insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform_job(DeliverAcceptFollowWorker, %{"follow_id" => follow.id})
    end

    test "returns {:error, reason} on delivery failure" do
      Req.Test.stub(:federation, fn conn ->
        Req.Test.transport_error(conn, :timeout)
      end)

      person = person_fixture()
      person = %{person | private_key: private_key_pem()}
      follow = insert_accepted_follow(remote_actor_uri(), person.uri)

      assert {:error, _reason} =
               perform_job(DeliverAcceptFollowWorker, %{"follow_id" => follow.id})
    end

    test "gives each Accept of one follow its own id" do
      capture_delivery()
      follow = insert_accepted_follow(remote_actor_uri(), person_fixture().uri)

      for _ <- 1..2, do: perform_job(DeliverAcceptFollowWorker, %{"follow_id" => follow.id})

      assert_received {:delivered, %{"id" => first}}
      assert_received {:delivered, %{"id" => second}}
      assert first != second
    end

    test "names the follow it answers, not a later one" do
      capture_delivery()
      follow = insert_accepted_follow(remote_actor_uri(), person_fixture().uri)

      args = %{"follow_id" => follow.id, "follow_uri" => "https://remote.example.com/follows/1"}
      assert :ok = perform_job(DeliverAcceptFollowWorker, args)

      assert_received {:delivered,
                       %{"object" => %{"id" => "https://remote.example.com/follows/1"}}}
    end

    test "is cancelled once the follow is deleted" do
      args = %{"follow_id" => "11111111111", "follow_uri" => "urn:gone"}
      assert {:cancel, :not_found} = perform_job(DeliverAcceptFollowWorker, args)
    end

    test "retries for hours, but not when the server refuses" do
      assert %{changes: %{max_attempts: 15}} = DeliverAcceptFollowWorker.new(%{})
      stub_status(503)
      follow = insert_accepted_follow(remote_actor_uri(), person_fixture().uri)

      assert {:error, {:http_error, 503}} =
               perform_job(DeliverAcceptFollowWorker, %{
                 "follow_id" => follow.id,
                 "follow_uri" => follow.uri
               })

      stub_status(403)

      assert {:cancel, {:http_error, 403}} =
               perform_job(DeliverAcceptFollowWorker, %{
                 "follow_id" => follow.id,
                 "follow_uri" => follow.uri
               })
    end

    test "is cancelled once the follow has ended" do
      follow = insert_accepted_follow(remote_actor_uri(), person_fixture().uri)
      follow |> Follow.unfollow_changeset() |> Repo.update!()

      assert {:cancel, :superseded} =
               perform_job(DeliverAcceptFollowWorker, %{
                 "follow_id" => follow.id,
                 "follow_uri" => follow.uri
               })
    end

    test "builds an Accept{Follow} activity with correct structure" do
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
      follow = insert_accepted_follow(remote_actor_uri(), person.uri)

      :ok = perform_job(DeliverAcceptFollowWorker, %{"follow_id" => follow.id})

      activity = Agent.get(delivered, & &1)
      assert activity["type"] == "Accept"
      assert String.starts_with?(activity["id"], Revix.URLs.accept_uri(follow.id) <> "#")
      assert activity["actor"] == follow.following_uri
      assert activity["object"]["type"] == "Follow"
      assert activity["object"]["id"] == follow.uri
      assert activity["object"]["actor"] == follow.follower_uri
      assert activity["object"]["object"] == follow.following_uri
    end
  end
end
