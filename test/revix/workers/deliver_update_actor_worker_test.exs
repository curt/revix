defmodule Revix.Workers.DeliverUpdateActorWorkerTest do
  use Revix.DataCase, async: false

  alias Revix.Follows.Follow
  alias Revix.Workers.DeliverUpdateActorWorker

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
      uri: "tag:revix,2026-05-14:follow:#{id}",
      follower_uri: follower_uri,
      following_uri: following_uri,
      origin: :remote,
      accepted_at: DateTime.utc_now(:second)
    })
    |> Repo.insert!()
  end

  defp local_person_with_key(attrs \\ %{}) do
    person = person_fixture(attrs)

    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
        private_key: private_key_pem()
      )
    )
  end

  defp perform(person_id) do
    perform_job(DeliverUpdateActorWorker, %{"person_id" => person_id})
  end

  # Records every request path, so a test can assert one was never made.
  defp record_requests do
    {:ok, agent} = Agent.start_link(fn -> [] end)

    Req.Test.stub(:federation, fn conn ->
      Agent.update(agent, &[conn.request_path | &1])

      case conn.method do
        "GET" ->
          name = conn.request_path |> String.split("/") |> List.last()
          Req.Test.json(conn, remote_actor_map("https://remote.example.com/users/#{name}"))

        _ ->
          conn
          |> Plug.Conn.put_resp_header("content-type", "text/plain")
          |> Plug.Conn.send_resp(202, "")
      end
    end)

    agent
  end

  defp requested_paths(agent), do: Agent.get(agent, & &1)

  describe "perform/1" do
    test "skips a blocked follower" do
      person = local_person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      insert_accepted_follow("https://remote.example.com/users/bob", person.uri)

      {:ok, _} =
        Revix.Blocks.create_block(%{
          "kind" => "user",
          "value" => "https://remote.example.com/users/bob"
        })

      requests = record_requests()
      perform(person.id)

      paths = requested_paths(requests)
      assert "/users/alice/inbox" in paths
      refute Enum.any?(paths, &String.contains?(&1, "bob"))
    end

    test "delivers an Update{Person} activity with the tagline as summary to each follower" do
      delivered = Agent.start_link(fn -> [] end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, fn list -> [Jason.decode!(body) | list] end)

            conn
            |> Plug.Conn.put_resp_header("content-type", "text/plain")
            |> Plug.Conn.send_resp(202, "")

          "GET" ->
            Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = local_person_with_key()

      {:ok, person} =
        Revix.People.update_person_summary(person, %{summary: "**Coffee** and maps."})

      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(person.id)

      assert [activity] = Agent.get(delivered, & &1)
      assert activity["type"] == "Update"
      assert activity["actor"] == person.uri
      assert String.starts_with?(activity["id"], person.uri <> "#update-")
      assert activity["object"]["type"] == "Person"
      assert activity["object"]["id"] == person.uri
      assert activity["object"]["summary"] == person.summary_html
      assert activity["object"]["summary"] =~ "<strong>Coffee</strong>"
      assert "https://www.w3.org/ns/activitystreams#Public" in activity["to"]
      assert [followers_url] = activity["cc"]
      assert String.ends_with?(followers_url, "/people/#{person.id}/followers")
    end

    test "gives each delivery its own Update id, even within the same second" do
      delivered = Agent.start_link(fn -> [] end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, &[Jason.decode!(body) | &1])

            conn
            |> Plug.Conn.put_resp_header("content-type", "text/plain")
            |> Plug.Conn.send_resp(202, "")

          "GET" ->
            Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = local_person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(person.id)
      assert :ok = perform(person.id)

      assert [second, first] = Agent.get(delivered, & &1)
      assert String.starts_with?(first["id"], person.uri <> "#update-")
      assert String.starts_with?(second["id"], person.uri <> "#update-")
      refute first["id"] == second["id"]
    end

    test "omits summary from the actor object when the summary is blank" do
      delivered = Agent.start_link(fn -> [] end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, fn list -> [Jason.decode!(body) | list] end)

            conn
            |> Plug.Conn.put_resp_header("content-type", "text/plain")
            |> Plug.Conn.send_resp(202, "")

          "GET" ->
            Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = local_person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(person.id)

      assert [activity] = Agent.get(delivered, & &1)
      refute Map.has_key?(activity["object"], "summary")
    end

    test "returns :ok with no delivery when the person has no followers" do
      person = local_person_with_key()

      assert :ok = perform(person.id)
    end

    test "skips a follower whose inbox can't be resolved and delivers to the rest" do
      {:ok, agent} = Agent.start_link(fn -> [] end)

      Req.Test.stub(:federation, fn conn ->
        Agent.update(agent, &[{conn.method, conn.request_path} | &1])

        case {conn.method, conn.request_path} do
          {"GET", "/users/bob"} -> Plug.Conn.send_resp(conn, 404, "")
          {"GET", _} -> Req.Test.json(conn, remote_actor_map())
          {"POST", _} -> Plug.Conn.send_resp(conn, 202, "")
        end
      end)

      person = local_person_with_key()
      insert_accepted_follow("https://remote.example.com/users/bob", person.uri)
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(person.id)

      posts = for {"POST", path} <- Agent.get(agent, & &1), do: path
      assert posts == ["/users/alice/inbox"]
    end

    test "returns :ok when inbox delivery fails for a follower" do
      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" -> Req.Test.transport_error(conn, :timeout)
          "GET" -> Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = local_person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(person.id)
    end
  end
end
