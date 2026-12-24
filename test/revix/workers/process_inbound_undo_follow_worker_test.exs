defmodule Revix.Workers.ProcessInboundUndoFollowWorkerTest do
  use Revix.DataCase, async: false

  import Mox

  alias Revix.Follows.Follow
  alias Revix.Workers.ProcessInboundUndoFollowWorker

  import Revix.PeopleFixtures

  setup :verify_on_exit!

  @follower_uri "https://remote.example.com/users/alice"
  @follow_uri "https://remote.example.com/users/alice/follows/abc123"

  defp insert_active_follow(following_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(%{
      uri: @follow_uri,
      follower_uri: @follower_uri,
      following_uri: following_uri,
      origin: :remote,
      accepted_at: DateTime.utc_now(:second)
    })
    |> Repo.insert!()
  end

  describe "perform/1 with string URI object" do
    test "sets unfollowed_at when object is the follow URI" do
      person = person_fixture()
      insert_active_follow(person.uri)

      activity = %{
        "type" => "Undo",
        "id" => @follow_uri <> "#undo",
        "actor" => @follower_uri,
        "object" => @follow_uri
      }

      assert :ok =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      follow = Repo.get_by!(Follow, uri: @follow_uri)
      assert follow.unfollowed_at != nil
    end
  end

  describe "perform/1 with map object containing id" do
    test "sets unfollowed_at when object is a map with id" do
      person = person_fixture()
      insert_active_follow(person.uri)

      activity = %{
        "type" => "Undo",
        "id" => @follow_uri <> "#undo",
        "actor" => @follower_uri,
        "object" => %{
          "type" => "Follow",
          "id" => @follow_uri,
          "actor" => @follower_uri,
          "object" => person.uri
        }
      }

      assert :ok =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      follow = Repo.get_by!(Follow, uri: @follow_uri)
      assert follow.unfollowed_at != nil
    end
  end

  describe "perform/1 with map object without id" do
    test "sets unfollowed_at when object has actor+object but no id" do
      person = person_fixture()
      insert_active_follow(person.uri)

      activity = %{
        "type" => "Undo",
        "id" => @follow_uri <> "#undo",
        "actor" => @follower_uri,
        "object" => %{
          "type" => "Follow",
          "actor" => @follower_uri,
          "object" => person.uri
        }
      }

      assert :ok =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      follow = Repo.get_by!(Follow, uri: @follow_uri)
      assert follow.unfollowed_at != nil
    end
  end

  describe "perform/1 with an embedded follow whose id isn't stored" do
    defp undo_embedded(person, actor, embedded) do
      activity = %{
        "type" => "Undo",
        "id" => actor <> "#undo",
        "actor" => actor,
        "object" =>
          Map.merge(
            %{
              "type" => "Follow",
              "id" => @follow_uri <> "-newer",
              "actor" => @follower_uri,
              "object" => person.uri
            },
            embedded
          )
      }

      perform_job(ProcessInboundUndoFollowWorker, %{
        "activity" => activity,
        "person_id" => person.id
      })
    end

    setup do
      person = person_fixture()
      insert_active_follow(person.uri)
      %{person: person}
    end

    test "leaves the follow active and remembers the undone id", %{person: person} do
      assert :ok = undo_embedded(person, @follower_uri, %{})

      assert %Follow{unfollowed_at: nil, undone_uris: [@follow_uri <> "-newer"]} =
               Repo.get_by!(Follow, uri: @follow_uri)
    end

    test "resolves another URL of the followed person", %{person: person} do
      url = "http://localhost/fr/people/#{person.id}"

      assert :ok = undo_embedded(person, @follower_uri, %{"object" => url})
      assert [_] = Repo.get_by!(Follow, uri: @follow_uri).undone_uris

      assert :ok = undo_embedded(person, @follower_uri, %{"id" => nil, "object" => url})
      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get_by!(Follow, uri: @follow_uri)
    end

    test "ends a follow of someone who has left", %{person: person} do
      Repo.delete!(person)
      gone = person.uri

      assert :ok = undo_embedded(person, @follower_uri, %{"id" => nil, "object" => gone})
      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get_by!(Follow, uri: @follow_uri)
    end

    test "treats a null id as missing", %{person: person} do
      assert :ok = undo_embedded(person, @follower_uri, %{"id" => nil})
      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get_by!(Follow, uri: @follow_uri)
    end

    test "needs only the id when it is stored", %{person: person} do
      id_only = %{"id" => @follow_uri, "actor" => nil, "object" => nil}

      assert :ok = undo_embedded(person, @follower_uri, id_only)
      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get_by!(Follow, uri: @follow_uri)
    end

    test "leaves a follow of someone else active", %{person: person} do
      other = %{"object" => person_fixture().uri}

      assert :ok = undo_embedded(person, @follower_uri, other)
      assert %Follow{unfollowed_at: nil} = Repo.get_by!(Follow, uri: @follow_uri)
    end

    test "leaves the follow active when the sender isn't its actor", %{person: person} do
      assert :ok = undo_embedded(person, "https://evil.example.com/users/mallory", %{})
      assert %Follow{unfollowed_at: nil} = Repo.get_by!(Follow, uri: @follow_uri)
    end
  end

  describe "perform/1 with someone else's follow" do
    test "leaves the follow active when the object is its URI" do
      person = person_fixture()
      insert_active_follow(person.uri)

      activity = %{
        "type" => "Undo",
        "id" => "https://evil.example.com/undo/1",
        "actor" => "https://evil.example.com/users/mallory",
        "object" => @follow_uri
      }

      assert :ok =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      assert %Follow{unfollowed_at: nil} = Repo.get_by!(Follow, uri: @follow_uri)
    end

    test "leaves the follow active when the object is a Follow with its id" do
      person = person_fixture()
      insert_active_follow(person.uri)

      activity = %{
        "type" => "Undo",
        "id" => "https://evil.example.com/undo/2",
        "actor" => "https://evil.example.com/users/mallory",
        "object" => %{"type" => "Follow", "id" => @follow_uri, "object" => person.uri}
      }

      assert :ok =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      assert %Follow{unfollowed_at: nil} = Repo.get_by!(Follow, uri: @follow_uri)
    end
  end

  describe "perform/1 idempotency" do
    test "returns :ok when follow is not found (already undone or never existed)" do
      person = person_fixture()

      activity = %{
        "type" => "Undo",
        "id" => "https://remote.example.com/undo/unknown",
        "actor" => @follower_uri,
        "object" => "https://remote.example.com/follows/unknown"
      }

      assert :ok =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })
    end
  end

  describe "perform/1 with unrecognized object shape" do
    test "returns :ok and ignores unrecognized object format" do
      person = person_fixture()

      activity = %{
        "type" => "Undo",
        "id" => "https://remote.example.com/undo/weird",
        "actor" => @follower_uri,
        "object" => %{"type" => "Like", "unexpected" => "shape"}
      }

      assert :ok =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })
    end
  end

  describe "perform/1 normalize_result error propagation" do
    test "returns {:error, reason} when the undo returns an unexpected error" do
      Application.put_env(:revix, :follows_impl, Revix.FollowsMock)
      on_exit(fn -> Application.delete_env(:revix, :follows_impl) end)

      person = person_fixture()

      expect(Revix.FollowsMock, :undo_inbound_follow_by_uri, fn _actor_uri, _uri, _object ->
        {:error, :constraint_violation}
      end)

      activity = %{
        "type" => "Undo",
        "id" => "https://remote.example.com/undo/err",
        "actor" => @follower_uri,
        "object" => @follow_uri
      }

      assert {:error, :constraint_violation} =
               perform_job(ProcessInboundUndoFollowWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })
    end
  end
end
