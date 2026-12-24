defmodule Revix.Workers.DeliverLikeWorkerTest do
  use Revix.DataCase, async: false

  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.People.Person
  alias Revix.Workers.DeliverLikeWorker

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.FederationFixtures

  @remote_object_uri "https://remote.example.com/entries/abc"
  @bob_uri "https://remote.example.com/users/bob"
  @carol_uri "https://remote.example.com/users/carol"
  @missing_uri "https://remote.example.com/users/missing"

  defp insert_accepted_follow(follower_uri, following_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(%{
      uri: "tag:revix,2026-12-03:follow:#{id}",
      follower_uri: follower_uri,
      following_uri: following_uri,
      origin: :remote,
      accepted_at: DateTime.utc_now(:second)
    })
    |> Repo.insert!()
  end

  # Serves actors for alice, bob and carol (404 for anything else) and records
  # each inbox POST as %{path => decoded_activity}.
  defp capture_inbox_posts do
    {:ok, agent} = Agent.start_link(fn -> %{} end)

    Req.Test.stub(:federation, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/users/" <> name} when name in ["alice", "bob", "carol"] ->
          Req.Test.json(conn, remote_actor_map("https://remote.example.com/users/#{name}"))

        {"POST", path} ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          Agent.update(agent, &Map.put(&1, path, Jason.decode!(body)))

          conn
          |> Plug.Conn.put_resp_header("content-type", "text/plain")
          |> Plug.Conn.send_resp(202, "")

        _ ->
          Plug.Conn.send_resp(conn, 404, "not found")
      end
    end)

    agent
  end

  defp insert_like(author_uri, object_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Like{id: id}
    |> Like.create_changeset(%{
      like_uri: "https://example.com/likes/#{id}",
      author_uri: author_uri,
      object_uri: object_uri,
      origin: :local,
      published_at_utc: DateTime.utc_now(:second),
      published_at_local: NaiveDateTime.utc_now(:second),
      published_tz: "UTC"
    })
    |> Repo.insert!()
  end

  defp set_private_key(person) do
    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Person, person.id), private_key: private_key_pem())
    )
  end

  defp stub_with_remote_object do
    Req.Test.stub(:federation, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/entries/abc"} ->
          Req.Test.json(conn, %{
            "id" => @remote_object_uri,
            "type" => "Note",
            "attributedTo" => remote_actor_uri()
          })

        {"GET", "/users/alice"} ->
          Req.Test.json(conn, remote_actor_map())

        {"POST", "/users/alice/inbox"} ->
          conn
          |> Plug.Conn.put_resp_header("content-type", "text/plain")
          |> Plug.Conn.send_resp(202, "")
      end
    end)
  end

  describe "perform/1 with remote object" do
    test "delivers Like activity to object author's inbox and returns :ok" do
      stub_with_remote_object()

      person = person_fixture()
      set_private_key(person)
      like = insert_like(person.uri, @remote_object_uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
    end

    test "builds a Like activity with correct fields" do
      delivered = Agent.start_link(fn -> nil end) |> elem(1)

      Req.Test.stub(:federation, fn conn ->
        case {conn.method, conn.request_path} do
          {"GET", "/entries/abc"} ->
            Req.Test.json(conn, %{
              "id" => @remote_object_uri,
              "type" => "Note",
              "attributedTo" => remote_actor_uri()
            })

          {"GET", "/users/alice"} ->
            Req.Test.json(conn, remote_actor_map())

          {"POST", "/users/alice/inbox"} ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            Agent.update(delivered, fn _ -> Jason.decode!(body) end)

            conn
            |> Plug.Conn.put_resp_header("content-type", "text/plain")
            |> Plug.Conn.send_resp(202, "")
        end
      end)

      person = person_fixture()
      set_private_key(person)
      like = insert_like(person.uri, @remote_object_uri)

      :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})

      activity = Agent.get(delivered, & &1)
      assert activity["type"] == "Like"
      assert activity["id"] == like.like_uri
      assert activity["actor"] == like.author_uri
      assert activity["object"] == like.object_uri
    end

    test "returns {:error, reason} on delivery failure" do
      Req.Test.stub(:federation, fn conn ->
        case {conn.method, conn.request_path} do
          {"GET", "/entries/abc"} ->
            Req.Test.json(conn, %{
              "id" => @remote_object_uri,
              "type" => "Note",
              "attributedTo" => remote_actor_uri()
            })

          {"GET", "/users/alice"} ->
            Req.Test.json(conn, remote_actor_map())

          {"POST", _} ->
            Req.Test.transport_error(conn, :timeout)
        end
      end)

      person = person_fixture()
      set_private_key(person)
      like = insert_like(person.uri, @remote_object_uri)

      assert {:error, _reason} = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
    end

    test "returns {:error, :no_attributed_to} when the remote object has no author" do
      Req.Test.stub(:federation, fn conn ->
        Req.Test.json(conn, %{"id" => @remote_object_uri, "type" => "Note"})
      end)

      person = person_fixture()
      set_private_key(person)
      like = insert_like(person.uri, @remote_object_uri)

      assert {:error, :no_attributed_to} =
               perform_job(DeliverLikeWorker, %{"like_id" => like.id})
    end
  end

  describe "perform/1 with a remote object stored here" do
    test "names the like it was queued for, not a later one" do
      inboxes = capture_inbox_posts()

      checkin_fixture(%{
        origin: :remote,
        type: :note,
        uri: @remote_object_uri,
        author_uri: @bob_uri
      })

      like = insert_like(set_private_key(person_fixture()).uri, @remote_object_uri)
      args = %{"like_id" => like.id, "like_uri" => "https://example.com/likes/first"}

      assert :ok = perform_job(DeliverLikeWorker, args)
      assert %{"/users/bob/inbox" => activity} = Agent.get(inboxes, & &1)
      assert activity["id"] == "https://example.com/likes/first"
    end

    test "delivers the Like to the remote author's inbox, not to their local followers" do
      inboxes = capture_inbox_posts()

      liker = person_fixture()
      set_private_key(liker)
      follower_of_bob = person_fixture()
      insert_accepted_follow(follower_of_bob.uri, @bob_uri)
      insert_accepted_follow(@carol_uri, @bob_uri)

      checkin_fixture(%{
        origin: :remote,
        type: :note,
        uri: @remote_object_uri,
        author_uri: @bob_uri
      })

      like = insert_like(liker.uri, @remote_object_uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})

      assert %{"/users/bob/inbox" => activity} = posts = Agent.get(inboxes, & &1)
      assert Map.keys(posts) == ["/users/bob/inbox"]
      assert activity["type"] == "Like"
      assert activity["object"] == @remote_object_uri
    end

    test "fails the job when the remote author's inbox can't be resolved" do
      inboxes = capture_inbox_posts()

      liker = person_fixture()
      set_private_key(liker)

      checkin_fixture(%{
        origin: :remote,
        type: :note,
        uri: @remote_object_uri,
        author_uri: @missing_uri
      })

      like = insert_like(liker.uri, @remote_object_uri)

      assert {:error, _reason} = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      assert Agent.get(inboxes, & &1) == %{}
    end

    test "sends nothing when the remote author is blocked" do
      inboxes = capture_inbox_posts()
      liker = person_fixture()
      set_private_key(liker)

      checkin_fixture(%{
        origin: :remote,
        type: :note,
        uri: @remote_object_uri,
        author_uri: @bob_uri
      })

      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "user", "value" => @bob_uri})
      like = insert_like(liker.uri, @remote_object_uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      assert Agent.get(inboxes, & &1) == %{}
    end

    test "sends nothing when the remote author's domain is blocked" do
      inboxes = capture_inbox_posts()
      liker = person_fixture()
      set_private_key(liker)

      checkin_fixture(%{
        origin: :remote,
        type: :note,
        uri: @remote_object_uri,
        author_uri: @bob_uri
      })

      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "remote.example.com"})
      like = insert_like(liker.uri, @remote_object_uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      assert Agent.get(inboxes, & &1) == %{}
    end
  end

  describe "perform/1 with a remote object not stored here, blocked" do
    test "makes no request when the object's domain is blocked" do
      Req.Test.stub(:federation, fn conn ->
        flunk("Unexpected HTTP call: #{conn.method} #{conn.request_path}")
      end)

      liker = person_fixture()
      set_private_key(liker)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "remote.example.com"})
      like = insert_like(liker.uri, @remote_object_uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
    end

    test "sends nothing when the object's author is blocked" do
      {:ok, posts} = Agent.start_link(fn -> [] end)

      Req.Test.stub(:federation, fn conn ->
        case {conn.method, conn.request_path} do
          {"GET", "/entries/abc"} ->
            Req.Test.json(conn, %{
              "id" => @remote_object_uri,
              "type" => "Note",
              "attributedTo" => remote_actor_uri()
            })

          {"GET", "/users/alice"} ->
            Req.Test.json(conn, remote_actor_map())

          {"POST", path} ->
            Agent.update(posts, &[path | &1])
            Plug.Conn.send_resp(conn, 202, "")
        end
      end)

      liker = person_fixture()
      set_private_key(liker)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "user", "value" => remote_actor_uri()})
      like = insert_like(liker.uri, @remote_object_uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      assert Agent.get(posts, & &1) == []
    end
  end

  describe "perform/1 with local object" do
    test "delivers the Like to each follower of the entry's author" do
      inboxes = capture_inbox_posts()

      author = person_fixture()
      liker = person_fixture()
      set_private_key(liker)
      checkin = checkin_fixture(%{author_uri: author.uri})
      insert_accepted_follow(remote_actor_uri(), author.uri)
      insert_accepted_follow(@bob_uri, author.uri)
      insert_accepted_follow(@carol_uri, liker.uri)
      like = insert_like(liker.uri, checkin.uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})

      posts = Agent.get(inboxes, & &1)
      assert posts |> Map.keys() |> Enum.sort() == ["/users/alice/inbox", "/users/bob/inbox"]

      for {_path, activity} <- posts do
        assert activity["type"] == "Like"
        assert activity["id"] == like.like_uri
        assert activity["actor"] == liker.uri
        assert activity["object"] == checkin.uri
      end
    end

    test "sends nothing for an instance or private entry, or a reply under one" do
      inboxes = capture_inbox_posts()

      author = person_fixture()
      liker = person_fixture()
      set_private_key(liker)
      insert_accepted_follow(remote_actor_uri(), author.uri)
      private = checkin_fixture(%{author_uri: author.uri, visibility: :private})
      instance = post_fixture(%{author_uri: author.uri, visibility: :instance})
      reply = comment_fixture(Revix.People.Scope.for_person(author), instance)

      for object <- [private, instance, reply] do
        like = insert_like(liker.uri, object.uri)
        assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      end

      assert Agent.get(inboxes, & &1) == %{}
    end

    test "delivers the Like of a followers-only entry to the author's followers" do
      inboxes = capture_inbox_posts()

      author = person_fixture()
      liker = person_fixture()
      set_private_key(liker)
      insert_accepted_follow(remote_actor_uri(), author.uri)
      post = post_fixture(%{author_uri: author.uri, visibility: :followers})
      like = insert_like(liker.uri, post.uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      assert Agent.get(inboxes, &Map.keys/1) == ["/users/alice/inbox"]
    end

    test "a like of a reply under a followers-only post goes to the root author's followers" do
      inboxes = capture_inbox_posts()

      author = person_fixture()
      commenter = person_fixture()
      liker = person_fixture()
      set_private_key(liker)
      insert_accepted_follow(remote_actor_uri(), author.uri)
      insert_accepted_follow(@bob_uri, commenter.uri)
      post = post_fixture(%{author_uri: author.uri, visibility: :followers})
      reply = comment_fixture(Revix.People.Scope.for_person(commenter), post)
      like = insert_like(liker.uri, reply.uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      assert Agent.get(inboxes, &Map.keys/1) == ["/users/alice/inbox"]
    end

    test "skips a blocked follower of the entry's author" do
      inboxes = capture_inbox_posts()

      author = person_fixture()
      liker = person_fixture()
      set_private_key(liker)
      checkin = checkin_fixture(%{author_uri: author.uri})
      insert_accepted_follow(remote_actor_uri(), author.uri)
      insert_accepted_follow(@bob_uri, author.uri)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "user", "value" => @bob_uri})
      like = insert_like(liker.uri, checkin.uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})

      assert inboxes |> Agent.get(& &1) |> Map.keys() == ["/users/alice/inbox"]
    end

    test "returns :ok without HTTP requests when the author has no followers" do
      Req.Test.stub(:federation, fn conn ->
        flunk("Unexpected HTTP call: #{conn.method} #{conn.request_path}")
      end)

      liker = person_fixture()
      set_private_key(liker)
      checkin = checkin_fixture()
      like = insert_like(liker.uri, checkin.uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
    end

    test "returns :ok when delivery to a follower fails" do
      Req.Test.stub(:federation, fn conn ->
        case conn.method do
          "GET" -> Req.Test.json(conn, remote_actor_map())
          "POST" -> Req.Test.transport_error(conn, :timeout)
        end
      end)

      author = person_fixture()
      liker = person_fixture()
      set_private_key(liker)
      checkin = checkin_fixture(%{author_uri: author.uri})
      insert_accepted_follow(remote_actor_uri(), author.uri)
      like = insert_like(liker.uri, checkin.uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
    end

    test "skips followers whose inbox cannot be resolved" do
      inboxes = capture_inbox_posts()

      author = person_fixture()
      liker = person_fixture()
      set_private_key(liker)
      checkin = checkin_fixture(%{author_uri: author.uri})
      insert_accepted_follow(@missing_uri, author.uri)
      insert_accepted_follow(remote_actor_uri(), author.uri)
      like = insert_like(liker.uri, checkin.uri)

      assert :ok = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
      assert Agent.get(inboxes, &Map.keys/1) == ["/users/alice/inbox"]
    end

    test "does not deliver when the liker is not a local person" do
      Req.Test.stub(:federation, fn conn ->
        flunk("Unexpected HTTP call: #{conn.method} #{conn.request_path}")
      end)

      author = person_fixture()
      checkin = checkin_fixture(%{author_uri: author.uri})
      insert_accepted_follow(remote_actor_uri(), author.uri)

      %Person{}
      |> Person.remote_changeset(%{id: Revix.Ecto.Base58Id.autogenerate(), uri: @bob_uri})
      |> Repo.insert!()
      |> set_private_key()

      like = insert_like(@bob_uri, checkin.uri)

      assert {:error, :not_found} = perform_job(DeliverLikeWorker, %{"like_id" => like.id})
    end
  end
end
