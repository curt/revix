defmodule Revix.Workers.DeliverEntryWorkerTest do
  use Revix.DataCase, async: false

  alias Revix.Follows.Follow
  alias Revix.Workers.DeliverEntryWorker

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.FederationFixtures
  import Revix.MediaFixtures
  alias Revix.Entries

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

  defp perform(entry_id, activity_type) do
    perform_job(DeliverEntryWorker, %{
      "entry_id" => entry_id,
      "activity_type" => activity_type
    })
  end

  defp create_comment(scope, parent, attrs) do
    uri_fn = fn id -> "https://example.com/notes/#{id}" end
    {:ok, comment} = Entries.Notes.create_reply(scope, parent, attrs, uri_fn, uri_fn)
    comment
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
      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)
      insert_accepted_follow("https://remote.example.com/users/bob", person.uri)

      {:ok, _} =
        Revix.Blocks.create_block(%{
          "kind" => "user",
          "value" => "https://remote.example.com/users/bob"
        })

      requests = record_requests()
      assert :ok = perform(checkin.id, "Create")

      paths = requested_paths(requests)
      assert "/users/alice/inbox" in paths
      refute Enum.any?(paths, &String.contains?(&1, "bob"))
    end

    test "delivers Create activity to each accepted follower" do
      person = person_fixture()
      person = %{person | private_key: private_key_pem()}

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Create")
    end

    test "delivers Update activity to each accepted follower" do
      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Update")
    end

    test "delivers the entry's tags as hashtags" do
      delivered = Agent.start_link(fn -> nil end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, fn _ -> Jason.decode!(body) end)
            Plug.Conn.send_resp(conn, 202, "")

          "GET" ->
            Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      tag = Revix.TagsFixtures.tag_fixture(%{author_uri: person.uri, name: "Hiking"})
      Revix.TagsFixtures.entry_tag_fixture(checkin, tag)
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Update")

      assert Agent.get(delivered, & &1)["object"]["tag"] == [
               %{"type" => "Hashtag", "name" => "#checkin"},
               %{"type" => "Hashtag", "name" => "#Hiking", "href" => tag.uri}
             ]
    end

    test "delivers Delete activity with a Tombstone object" do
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

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Delete")

      activity = Agent.get(delivered, & &1)
      assert activity["type"] == "Delete"
      assert activity["object"]["type"] == "Tombstone"
      assert activity["object"]["id"] == checkin.uri
      assert activity["object"]["formerType"] == "Note"
    end

    test "returns :ok with no delivery when person has no followers" do
      person = person_fixture()
      checkin = checkin_fixture(%{author_uri: person.uri})

      assert :ok = perform(checkin.id, "Create")
    end

    test "returns :ok when inbox delivery fails for a follower" do
      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" -> Req.Test.transport_error(conn, :timeout)
          "GET" -> Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Create")
    end

    test "builds Create activity with correct fields" do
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

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Create")

      activity = Agent.get(delivered, & &1)
      assert activity["type"] == "Create"
      assert activity["actor"] == person.uri
      assert activity["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
      assert activity["cc"] == [RevixWeb.CanonicalRoutes.person_followers_url(person.id)]
      assert activity["object"]["type"] == "Note"
      assert activity["object"]["id"] == checkin.uri
      assert activity["object"]["attributedTo"] == person.uri
    end

    test "includes attachments in Create object when entry has images" do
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

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      image = image_fixture(%{author_uri: person.uri})
      entry_image_fixture(%{entry_id: checkin.id, image_id: image.id, position: 0})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Create")

      activity = Agent.get(delivered, & &1)
      assert [attachment] = activity["object"]["attachment"]
      assert attachment["type"] == "Document"
      assert attachment["mediaType"] == image.content_type
      assert is_binary(attachment["url"])
    end

    test "builds Create activity for post entries" do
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

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      post = post_fixture(%{author_uri: person.uri, name: "Worker Post"})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(post.id, "Create")

      activity = Agent.get(delivered, & &1)
      assert activity["object"]["type"] == "Note"
      assert activity["object"]["id"] == post.uri
      assert activity["object"]["name"] == "Worker Post"
      assert activity["cc"] == [RevixWeb.CanonicalRoutes.person_followers_url(person.id)]
    end

    test "builds Create activity for note entries" do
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
      scope = Revix.People.Scope.for_person(person)

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})

      comment =
        create_comment(scope, checkin, %{"content" => "Worker note", "published_tz" => "UTC"})

      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(comment.id, "Create")

      activity = Agent.get(delivered, & &1)
      assert activity["object"]["type"] == "Note"
      assert activity["object"]["id"] == comment.uri
      assert activity["object"]["inReplyTo"] == checkin.uri
    end

    test "builds Update activity with published and an #update- id" do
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

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      {:ok, updated_checkin} = Entries.update_local_checkin(checkin, %{"content" => "Edited"})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(updated_checkin.id, "Update")

      activity = Agent.get(delivered, & &1)
      assert activity["type"] == "Update"
      assert String.starts_with?(activity["id"], updated_checkin.uri <> "#update-")
      assert is_binary(activity["published"])
      assert activity["object"]["type"] == "Note"
    end

    test "gives each Update delivery its own id, even for the same modification" do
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

      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      {:ok, updated_checkin} = Entries.update_local_checkin(checkin, %{"content" => "Edited"})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(updated_checkin.id, "Update")
      assert :ok = perform(updated_checkin.id, "Update")

      assert [second, first] = Agent.get(delivered, & &1)
      assert String.starts_with?(first["id"], updated_checkin.uri <> "#update-")
      refute first["id"] == second["id"]
    end

    test "Create activity includes published matching published_at_utc" do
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

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Create")

      activity = Agent.get(delivered, & &1)
      assert activity["type"] == "Create"
      assert activity["published"] == DateTime.to_iso8601(checkin.published_at_utc)
      assert activity["id"] == checkin.uri <> "#create"
    end
  end

  describe "perform/1 for an entry deleted outright" do
    test "delivers the Delete after the row is gone" do
      delivered = Agent.start_link(fn -> nil end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, fn _ -> {conn.request_path, Jason.decode!(body)} end)
            Plug.Conn.send_resp(conn, 202, "")

          "GET" ->
            Req.Test.json(conn, remote_actor_map())
        end
      end)

      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      checkin = checkin_fixture(%{author_uri: person.uri})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      {:ok, _} = Entries.delete_entry(checkin)
      [job] = all_enqueued(worker: DeliverEntryWorker)

      assert :ok = perform_job(DeliverEntryWorker, job.args)

      assert {"/users/alice/inbox", activity} = Agent.get(delivered, & &1)
      assert activity["type"] == "Delete"
      assert activity["id"] == checkin.uri <> "#delete"
      assert activity["actor"] == person.uri
      assert activity["object"]["type"] == "Tombstone"
      assert activity["object"]["id"] == checkin.uri
      assert is_binary(activity["object"]["deleted"])
    end

    test "cancels a job whose entry is gone and whose args don't say what it was" do
      assert {:cancel, :not_found} = perform(Revix.Ecto.Base58Id.autogenerate(), "Delete")
    end

    test "cancels a Create whose entry is gone" do
      assert {:cancel, :not_found} = perform(Revix.Ecto.Base58Id.autogenerate(), "Create")
    end
  end

  describe "perform/1 for a reply to a remote entry stored here" do
    @bob_uri "https://remote.example.com/users/bob"

    # Records each inbox POST as {path, decoded_activity}, oldest first, and
    # serves an actor for any other GET.
    defp capture_posts do
      {:ok, agent} = Agent.start_link(fn -> [] end)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(agent, &(&1 ++ [{conn.request_path, Jason.decode!(body)}]))

            conn
            |> Plug.Conn.put_resp_header("content-type", "text/plain")
            |> Plug.Conn.send_resp(202, "")

          "GET" ->
            name = conn.request_path |> String.split("/") |> List.last()
            Req.Test.json(conn, remote_actor_map("https://remote.example.com/users/#{name}"))
        end
      end)

      agent
    end

    defp posted_paths(agent), do: agent |> Agent.get(& &1) |> Enum.map(&elem(&1, 0))

    defp replier do
      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      person
    end

    defp reply_to_remote_note(person) do
      parent = checkin_fixture(%{origin: :remote, type: :note, author_uri: @bob_uri})
      scope = Revix.People.Scope.for_person(person)
      create_comment(scope, parent, %{"content" => "Nice one", "published_tz" => "UTC"})
    end

    test "delivers the Create to the parent's author, who doesn't follow the replier" do
      person = replier()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      reply = reply_to_remote_note(person)
      posts = capture_posts()

      assert :ok = perform(reply.id, "Create")

      assert Enum.sort(posted_paths(posts)) == ["/users/alice/inbox", "/users/bob/inbox"]

      for {_path, activity} <- Agent.get(posts, & &1) do
        assert activity["type"] == "Create"
        assert @bob_uri in activity["cc"]
        assert @bob_uri in activity["object"]["cc"]
        assert [%{"type" => "Mention", "href" => @bob_uri}] = activity["object"]["tag"]
      end
    end

    test "delivers once to a parent's author who also follows the replier" do
      person = replier()
      insert_accepted_follow(@bob_uri, person.uri)
      reply = reply_to_remote_note(person)
      posts = capture_posts()

      assert :ok = perform(reply.id, "Create")

      assert posted_paths(posts) == ["/users/bob/inbox"]
    end

    test "delivers the Update, cc'ing the parent's author" do
      person = replier()
      reply = reply_to_remote_note(person)
      posts = capture_posts()

      assert :ok = perform(reply.id, "Update")

      assert [{"/users/bob/inbox", activity}] = Agent.get(posts, & &1)
      assert activity["type"] == "Update"
      assert @bob_uri in activity["cc"]
    end

    test "delivers the Delete to the parent's author" do
      person = replier()
      reply = reply_to_remote_note(person)
      posts = capture_posts()

      assert :ok = perform(reply.id, "Delete")

      assert [{"/users/bob/inbox", %{"type" => "Delete"}}] = Agent.get(posts, & &1)
    end

    test "skips the parent's author when their inbox can't be resolved" do
      person = replier()
      reply = reply_to_remote_note(person)

      Req.Test.stub(:federation, fn conn ->
        flunk_unless_get(conn)
        Plug.Conn.send_resp(conn, 404, "not found")
      end)

      assert :ok = perform(reply.id, "Create")
    end

    test "neither delivers to nor mentions a blocked parent's author" do
      person = replier()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      reply = reply_to_remote_note(person)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "user", "value" => @bob_uri})
      posts = capture_posts()

      assert :ok = perform(reply.id, "Create")

      assert [{"/users/alice/inbox", activity}] = Agent.get(posts, & &1)
      refute @bob_uri in activity["cc"]
      refute Map.has_key?(activity["object"], "tag")
    end

    test "delivers a reply to a local entry only to followers" do
      person = replier()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      scope = Revix.People.Scope.for_person(person)
      checkin = checkin_fixture(%{author_uri: @bob_uri})
      reply = create_comment(scope, checkin, %{"content" => "Hi", "published_tz" => "UTC"})
      posts = capture_posts()

      assert :ok = perform(reply.id, "Create")

      assert [{"/users/alice/inbox", activity}] = Agent.get(posts, & &1)
      refute @bob_uri in activity["cc"]
      refute Map.has_key?(activity["object"], "tag")
    end

    test "withdraws a deleted draft's comments from everyone sent them" do
      person = replier()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      scope = Revix.People.Scope.for_person(person)

      for visibility <- [:public, :followers] do
        draft = draft_post_fixture(%{author_uri: person.uri, visibility: visibility})
        comment = draft_comment_fixture(scope, draft)

        from_bob =
          checkin_fixture(%{
            origin: :remote,
            type: :note,
            author_uri: @bob_uri,
            in_reply_to_uri: comment.uri
          })

        answer = draft_comment_fixture(scope, from_bob)
        posts = capture_posts()
        Repo.delete_all(Oban.Job)

        {:ok, _} = Entries.delete_entry(draft)

        for job <- all_enqueued(worker: DeliverEntryWorker),
            do: assert(:ok = perform_job(DeliverEntryWorker, job.args))

        sent = Agent.get(posts, & &1)

        assert Enum.sort(for {path, activity} <- sent, do: {path, activity["object"]["id"]}) ==
                 Enum.sort([
                   {"/users/alice/inbox", comment.uri},
                   {"/users/alice/inbox", answer.uri},
                   {"/users/bob/inbox", answer.uri}
                 ])

        for {_path, activity} <- sent do
          assert activity["type"] == "Delete"
          assert activity["object"]["type"] == "Tombstone"
          refute Map.has_key?(activity["object"], "content")
        end
      end
    end

    test "withdraws a comment on another's followers-only draft from that author's followers" do
      root_author = person_fixture()
      insert_accepted_follow(remote_actor_uri(), root_author.uri)
      person = replier()
      insert_accepted_follow(@bob_uri, person.uri)
      draft = draft_post_fixture(%{author_uri: root_author.uri, visibility: :followers})
      draft_comment_fixture(Revix.People.Scope.for_person(person), draft)
      posts = capture_posts()

      {:ok, _} = Entries.delete_entry(draft)
      [job] = all_enqueued(worker: DeliverEntryWorker)
      assert :ok = perform_job(DeliverEntryWorker, job.args)

      assert posted_paths(posts) == ["/users/alice/inbox"]
    end

    defp flunk_unless_get(%{method: "GET"}), do: :ok
    defp flunk_unless_get(conn), do: flunk("Unexpected #{conn.method} #{conn.request_path}")
  end

  describe "perform/1 with post visibility" do
    defp person_with_key do
      person = person_fixture()

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Revix.People.Person, person.id),
          private_key: private_key_pem()
        )
      )

      Repo.get!(Revix.People.Person, person.id)
    end

    defp capture_deliveries do
      delivered = Agent.start_link(fn -> [] end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, fn acc -> [Jason.decode!(body) | acc] end)

            conn
            |> Plug.Conn.put_resp_header("content-type", "text/plain")
            |> Plug.Conn.send_resp(202, "")

          "GET" ->
            Req.Test.json(conn, remote_actor_map())
        end
      end)

      delivered
    end

    defp comment_on_draft do
      person = person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      draft = draft_post_fixture(%{author_uri: person.uri})
      scope = Revix.People.Scope.for_person(person)
      {scope, draft, draft_comment_fixture(scope, draft)}
    end

    test "a comment on a draft, or a reply below it, is not delivered" do
      delivered = capture_deliveries()
      {scope, _draft, comment} = comment_on_draft()
      reply = draft_comment_fixture(scope, comment)

      for note <- [comment, reply], type <- ["Create", "Update"] do
        assert :ok = perform(note.id, type)
      end

      assert Agent.get(delivered, & &1) == []
    end

    test "a draft itself is not delivered" do
      delivered = capture_deliveries()
      {_scope, draft, _comment} = comment_on_draft()

      assert :ok = perform(draft.id, "Update")
      assert Agent.get(delivered, & &1) == []
    end

    test "deleting a comment on a draft still tells followers, without its content" do
      delivered = capture_deliveries()
      {_scope, _draft, comment} = comment_on_draft()
      {:ok, _} = Entries.tombstone_entry(comment)

      assert :ok = perform(comment.id, "Delete")

      assert [%{"type" => "Delete", "object" => object}] = Agent.get(delivered, & &1)
      assert object["type"] == "Tombstone"
      assert object["id"] == comment.uri
      refute Map.has_key?(object, "content")
    end

    test "an edit to a comment on a draft goes out once the draft is published" do
      delivered = capture_deliveries()
      {_scope, draft, comment} = comment_on_draft()

      draft
      |> Ecto.Changeset.change(
        published_at_utc: DateTime.utc_now(:second),
        published_at_local: NaiveDateTime.utc_now(:second),
        published_tz: "UTC"
      )
      |> Repo.update!()

      assert :ok = perform(comment.id, "Update")
      assert [%{"type" => "Update"}] = Agent.get(delivered, & &1)
    end

    test "a comment left by a deleted draft sends only its Delete" do
      delivered = capture_deliveries()
      person = person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      scope = Revix.People.Scope.for_person(person)
      comment = draft_comment_fixture(scope, deleted_draft_fixture())

      for type <- ["Create", "Update", "Delete"], do: assert(:ok = perform(comment.id, type))

      assert [%{"type" => "Delete"}] = Agent.get(delivered, & &1)
    end

    test "an edit to a reply to an erased comment goes out as its post does" do
      delivered = capture_deliveries()
      person = person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      scope = Revix.People.Scope.for_person(person)

      for {visibility, sent} <- [public: 1, private: 0] do
        post = post_fixture(%{author_uri: person.uri, visibility: visibility})
        reply = draft_comment_fixture(scope, erased_comment_fixture(scope, post))
        Agent.update(delivered, fn _ -> [] end)

        assert :ok = perform(reply.id, "Update")
        assert length(Agent.get(delivered, & &1)) == sent
      end
    end

    test "an edit to a comment whose remote parent is gone is delivered" do
      delivered = capture_deliveries()
      person = person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      parent = undated_remote_note_fixture()
      comment = comment_fixture(Revix.People.Scope.for_person(person), parent)
      Repo.delete!(parent)

      assert :ok = perform(comment.id, "Update")
      assert [%{"type" => "Update"}] = Agent.get(delivered, & &1)
    end

    test "a reply to an undated remote note is delivered" do
      delivered = capture_deliveries()
      person = person_with_key()
      insert_accepted_follow(remote_actor_uri(), person.uri)
      scope = Revix.People.Scope.for_person(person)
      reply = comment_fixture(scope, undated_remote_note_fixture())

      assert :ok = perform(reply.id, "Create")
      assert [%{"type" => "Create"} | _] = Agent.get(delivered, & &1)
    end

    test "public post is addressed to Public with followers in cc" do
      delivered = capture_deliveries()
      person = person_with_key()
      post = post_fixture(%{author_uri: person.uri, visibility: :public})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(post.id, "Create")

      [activity] = Agent.get(delivered, & &1)
      assert activity["to"] == ["https://www.w3.org/ns/activitystreams#Public"]

      assert activity["cc"] == [
               RevixWeb.CanonicalRoutes.person_followers_url(person.id)
             ]

      assert activity["object"]["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
    end

    test "followers post is addressed to the followers collection without Public" do
      delivered = capture_deliveries()
      person = person_with_key()
      post = post_fixture(%{author_uri: person.uri, visibility: :followers})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(post.id, "Create")

      [activity] = Agent.get(delivered, & &1)

      assert activity["to"] == [
               RevixWeb.CanonicalRoutes.person_followers_url(person.id)
             ]

      assert activity["cc"] == []

      assert activity["object"]["to"] == [
               RevixWeb.CanonicalRoutes.person_followers_url(person.id)
             ]

      assert activity["object"]["cc"] == []
    end

    test "private post is not delivered at all" do
      delivered = capture_deliveries()
      person = person_with_key()
      post = post_fixture(%{author_uri: person.uri, visibility: :private})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(post.id, "Create")
      assert :ok = perform(post.id, "Update")
      assert Agent.get(delivered, & &1) == []
    end

    test "instance post is not delivered to remote inboxes" do
      delivered = capture_deliveries()
      person = person_with_key()
      post = post_fixture(%{author_uri: person.uri, visibility: :instance})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(post.id, "Create")
      assert Agent.get(delivered, & &1) == []
    end

    test "followers checkin is addressed to the followers collection without Public" do
      delivered = capture_deliveries()
      person = person_with_key()
      checkin = checkin_fixture(%{author_uri: person.uri, visibility: :followers})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Create")

      [activity] = Agent.get(delivered, & &1)

      assert activity["to"] == [
               RevixWeb.CanonicalRoutes.person_followers_url(person.id)
             ]

      assert activity["cc"] == []

      assert activity["object"]["to"] == [
               RevixWeb.CanonicalRoutes.person_followers_url(person.id)
             ]

      assert activity["object"]["cc"] == []
    end

    test "a comment on a private post is not delivered" do
      delivered = capture_deliveries()
      commenter = person_with_key()
      insert_accepted_follow(remote_actor_uri(), commenter.uri)
      post = post_fixture(%{visibility: :private})
      comment = comment_fixture(Revix.People.Scope.for_person(commenter), post)

      assert :ok = perform(comment.id, "Create")
      assert Agent.get(delivered, & &1) == []
    end

    test "a reply under an instance checkin is not delivered" do
      delivered = capture_deliveries()
      commenter = person_with_key()
      insert_accepted_follow(remote_actor_uri(), commenter.uri)
      scope = Revix.People.Scope.for_person(commenter)
      checkin = checkin_fixture(%{visibility: :instance})
      reply = reply_fixture(scope, comment_fixture(scope, checkin))

      assert :ok = perform(reply.id, "Create")
      assert Agent.get(delivered, & &1) == []
    end

    test "a reply under a followers post goes to the root author's followers only" do
      {:ok, inboxes} = Agent.start_link(fn -> %{} end)

      Req.Test.stub(:federation, fn conn ->
        case {conn.method, conn.request_path} do
          {"GET", "/users/" <> name} ->
            Req.Test.json(conn, remote_actor_map("https://remote.example.com/users/#{name}"))

          {"POST", path} ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(inboxes, &Map.put(&1, path, Jason.decode!(body)))
            Plug.Conn.send_resp(conn, 202, "")
        end
      end)

      author = person_fixture()
      commenter = person_with_key()
      insert_accepted_follow("https://remote.example.com/users/alice", author.uri)
      insert_accepted_follow("https://remote.example.com/users/bob", commenter.uri)
      post = post_fixture(%{author_uri: author.uri, visibility: :followers})
      scope = Revix.People.Scope.for_person(commenter)
      reply = reply_fixture(scope, comment_fixture(scope, post))
      followers = RevixWeb.CanonicalRoutes.person_followers_url(author.id)

      assert :ok = perform(reply.id, "Create")

      assert [{"/users/alice/inbox", activity}] = Agent.get(inboxes, &Map.to_list/1)
      assert {activity["to"], activity["cc"]} == {[followers], []}
      assert {activity["object"]["to"], activity["object"]["cc"]} == {[followers], []}
    end

    test "a comment on a public post goes to Public" do
      delivered = capture_deliveries()
      commenter = person_with_key()
      insert_accepted_follow(remote_actor_uri(), commenter.uri)
      post = post_fixture(%{visibility: :public})
      comment = comment_fixture(Revix.People.Scope.for_person(commenter), post)

      assert :ok = perform(comment.id, "Create")

      [activity] = Agent.get(delivered, & &1)
      assert activity["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
    end

    test "private checkin is not delivered at all" do
      delivered = capture_deliveries()
      person = person_with_key()
      checkin = checkin_fixture(%{author_uri: person.uri, visibility: :private})
      insert_accepted_follow(remote_actor_uri(), person.uri)

      assert :ok = perform(checkin.id, "Create")
      assert Agent.get(delivered, & &1) == []
    end
  end
end
