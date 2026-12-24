defmodule Revix.FollowsTest do
  use Revix.DataCase, async: false

  import Revix.PeopleFixtures
  import Revix.FederationFixtures

  alias Revix.Follows
  alias Revix.Follows.Follow

  setup do
    stub_actor()
    scope = person_scope_fixture()
    %{scope: scope}
  end

  describe "follow/2" do
    test "creates a new follow record", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"

      assert {:ok, %Follow{} = follow} = Follows.follow(scope, target_uri)
      assert follow.follower_uri == scope.person.uri
      assert follow.following_uri == target_uri
      assert follow.origin == :local
      assert is_nil(follow.unfollowed_at)
      assert follow.uri == Revix.URLs.follow_uri(follow.id)
    end

    test "returns {:error, :self_follow} when following self", %{scope: scope} do
      assert {:error, :self_follow} = Follows.follow(scope, scope.person.uri)
    end

    test "resolves the actor document's canonical id, not the input URL", %{scope: scope} do
      canonical_uri = "https://remote.example.com/users/alice"
      profile_url = "https://remote.example.com/@alice"
      stub_actor(profile_url, %{"id" => canonical_uri})

      assert {:ok, %Follow{} = follow} = Follows.follow(scope, profile_url)
      assert follow.following_uri == canonical_uri
    end

    test "returns an error and inserts no record when the actor cannot be resolved", %{
      scope: scope
    } do
      stub_actor_not_found()

      assert {:error, _reason} =
               Follows.follow(scope, "https://remote.example.com/users/missing")

      assert Follows.get_following_for_person(scope.person.uri) == []
    end

    test "does not perform an HTTP fetch when following a local person", %{scope: scope} do
      target = person_fixture()

      Req.Test.stub(:federation, fn _conn -> raise "unexpected federation HTTP call" end)

      assert {:ok, %Follow{} = follow} = Follows.follow(scope, target.uri)
      assert follow.following_uri == target.uri
    end

    test "following a local person is accepted immediately", %{scope: scope} do
      target = person_fixture()

      assert {:ok, %Follow{} = follow} = Follows.follow(scope, target.uri)
      assert follow.accepted_at != nil
      assert follow.origin == :local
      assert Follows.follower_of?(scope.person.uri, target.uri)
    end

    test "following a local person does not enqueue a DeliverFollowWorker", %{scope: scope} do
      target = person_fixture()

      {:ok, _follow} = Follows.follow(scope, target.uri)

      refute_enqueued(worker: Revix.Workers.DeliverFollowWorker)
    end

    test "following a local person broadcasts :follows_updated", %{scope: scope} do
      target = person_fixture()
      Follows.subscribe_to_follows(target.uri)

      {:ok, _follow} = Follows.follow(scope, target.uri)

      assert_receive :follows_updated
    end

    test "re-following a local person comes back accepted", %{scope: scope} do
      target = person_fixture()
      {:ok, follow} = Follows.follow(scope, target.uri)
      {:ok, _} = Follows.unfollow(scope, target.uri)

      {:ok, refollowed} = Follows.follow(scope, target.uri)

      assert refollowed.id == follow.id
      assert is_nil(refollowed.unfollowed_at)
      assert refollowed.accepted_at != nil
      assert Follows.following?(scope.person.uri, target.uri)
    end

    test "is idempotent when already following", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, original} = Follows.follow(scope, target_uri)
      {:ok, again} = Follows.follow(scope, target_uri)
      assert original.id == again.id
    end

    test "re-follows after unfollowing", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.unfollow(scope, target_uri)
      {:ok, refollowed} = Follows.follow(scope, target_uri)
      assert refollowed.id == follow.id
      assert is_nil(refollowed.unfollowed_at)
    end

    test "re-following after unfollowing sends the Follow under a fresh id", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.unfollow(scope, target_uri)
      {:ok, refollowed} = Follows.follow(scope, target_uri)

      assert refollowed.uri != follow.uri
      assert "/follows/" <> _ = URI.parse(refollowed.uri).path
      assert Repo.get!(Follow, follow.id).uri == refollowed.uri
    end

    test "re-following after a reject sends the Follow under a fresh id", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.reject_outbound_follow(follow.uri, target_uri)
      {:ok, refollowed} = Follows.follow(scope, target_uri)

      assert refollowed.uri != follow.uri
      assert Repo.get!(Follow, follow.id).uri == refollowed.uri
    end

    test "re-following replaces a legacy tag: id with an HTTPS one", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"

      legacy =
        insert_follow(%{
          uri: "tag:revix,2026-08-01:follow:legacy",
          follower_uri: scope.person.uri,
          following_uri: target_uri,
          origin: :local
        })
        |> Follow.unfollow_changeset()
        |> Repo.update!()

      {:ok, refollowed} = Follows.follow(scope, target_uri)

      assert refollowed.id == legacy.id
      assert {:ok, %Follow{id: id}} = Follows.get_local_follow(token(refollowed.uri))
      assert id == legacy.id
    end

    test "re-sending a pending follow keeps its id", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, original} = Follows.follow(scope, target_uri)
      {:ok, again} = Follows.follow(scope, target_uri)

      assert again.uri == original.uri
    end

    test "enqueues a DeliverFollowWorker", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)

      assert_enqueued(
        worker: Revix.Workers.DeliverFollowWorker,
        args: %{"follow_id" => follow.id, "follow_uri" => follow.uri}
      )
    end
  end

  describe "get_deliverable_followers/1" do
    test "returns accepted followers except blocked ones", %{scope: scope} do
      person_uri = scope.person.uri

      for follower <- ["https://ok.test/users/a", "https://blocked.test/users/b"] do
        {:ok, follow} =
          Follows.upsert_inbound_follow(%{
            uri: "#{follower}/follows/1",
            follower_uri: follower,
            following_uri: person_uri
          })

        follow |> Follow.accept_changeset() |> Revix.Repo.update!()
      end

      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "blocked.test"})

      assert [%Follow{follower_uri: "https://ok.test/users/a"}] =
               Follows.get_deliverable_followers(person_uri)
    end
  end

  describe "unfollow/2" do
    test "soft-deletes an active follow", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, _} = Follows.follow(scope, target_uri)
      assert {:ok, %Follow{} = follow} = Follows.unfollow(scope, target_uri)
      assert follow.unfollowed_at != nil
    end

    test "unfollows an account that was blocked after the follow", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, _} = Follows.follow(scope, target_uri)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "user", "value" => target_uri})

      assert {:ok, %Follow{} = follow} = Follows.unfollow(scope, target_uri)
      assert follow.unfollowed_at != nil
    end

    test "returns {:error, :not_found} when not following", %{scope: scope} do
      assert {:error, :not_found} =
               Follows.unfollow(scope, "https://remote.example.com/users/nobody")
    end

    test "returns {:error, :not_found} after already unfollowing", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, _} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.unfollow(scope, target_uri)
      assert {:error, :not_found} = Follows.unfollow(scope, target_uri)
    end

    test "enqueues a DeliverUndoFollowWorker", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.unfollow(scope, target_uri)

      assert_enqueued(
        worker: Revix.Workers.DeliverUndoFollowWorker,
        args: %{"follow_id" => follow.id, "follow_uri" => follow.uri}
      )
    end

    test "resolves a differently-shaped URI back to the stored following_uri", %{scope: scope} do
      canonical_uri = "https://remote.example.com/users/alice"
      profile_url = "https://remote.example.com/@alice"
      stub_actor(profile_url, %{"id" => canonical_uri})

      {:ok, follow} = Follows.follow(scope, profile_url)
      assert follow.following_uri == canonical_uri

      assert {:ok, %Follow{} = unfollowed} = Follows.unfollow(scope, profile_url)
      assert unfollowed.id == follow.id
      assert unfollowed.unfollowed_at != nil
    end

    test "unfollowing a local person skips the DeliverUndoFollowWorker and broadcasts",
         %{scope: scope} do
      target = person_fixture()
      {:ok, _} = Follows.follow(scope, target.uri)
      Follows.subscribe_to_follows(target.uri)

      assert {:ok, %Follow{} = follow} = Follows.unfollow(scope, target.uri)
      assert follow.unfollowed_at != nil

      refute_enqueued(worker: Revix.Workers.DeliverUndoFollowWorker)
      assert_receive :follows_updated
    end
  end

  describe "accept_follow/2" do
    test "sets accepted_at on a pending follow", %{scope: scope} do
      local_uri = scope.person.uri
      Application.put_env(:revix, :follows, auto_accept: false)

      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)

      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: local_uri
        })

      assert is_nil(follow.accepted_at)
      assert {:ok, accepted} = Follows.accept_follow(scope, follow.id)
      assert accepted.accepted_at != nil
    end

    test "enqueues the Accept", %{scope: scope} do
      follow = pending(scope)
      {:ok, _} = Follows.accept_follow(scope, follow.id)

      assert_enqueued(
        worker: Revix.Workers.DeliverAcceptFollowWorker,
        args: %{"follow_id" => follow.id, "follow_uri" => follow.uri}
      )
    end

    test "leaves another person's follower, our own follow and an ended one", %{scope: scope} do
      theirs = pending(person_scope_fixture())
      ended = pending(scope)
      {:ok, _} = Follows.undo_inbound_follow_by_uri(ended.follower_uri, ended.uri)

      ours =
        insert_follow(%{
          follower_uri: "https://revix.example/people/dan",
          following_uri: scope.person.uri,
          origin: :local
        })

      for follow <- [theirs, ended, ours] do
        assert {:error, :not_found} = Follows.accept_follow(scope, follow.id)
        assert Repo.get!(Follow, follow.id).accepted_at == nil
      end

      refute_enqueued(worker: Revix.Workers.DeliverAcceptFollowWorker)
    end

    defp pending(scope) do
      insert_follow(%{
        follower_uri: "https://remote.example.com/users/pat",
        following_uri: scope.person.uri
      })
    end

    test "returns {:error, :not_found} for unknown id", %{scope: scope} do
      nonexistent = Revix.Ecto.Base58Id.autogenerate()
      assert {:error, :not_found} = Follows.accept_follow(scope, nonexistent)
    end
  end

  describe "accept_outbound_follow/2" do
    test "sets accepted_at when actor matches the stored following_uri", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)

      assert is_nil(follow.accepted_at)
      assert {:ok, accepted} = Follows.accept_outbound_follow(follow.uri, target_uri)
      assert accepted.accepted_at != nil
    end

    test "returns {:error, :actor_mismatch} and leaves accepted_at untouched when actor differs",
         %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)

      assert {:error, :actor_mismatch} =
               Follows.accept_outbound_follow(
                 follow.uri,
                 "https://remote.example.com/users/mallory"
               )

      refreshed = Revix.Repo.get!(Follow, follow.id)
      assert is_nil(refreshed.accepted_at)
    end

    test "returns {:error, :not_found} for unknown follow_uri" do
      assert {:error, :not_found} =
               Follows.accept_outbound_follow(
                 "https://remote.example.com/follows/unknown",
                 "https://remote.example.com/users/alice"
               )
    end
  end

  describe "a remote follow claiming a local follow's id" do
    @alice "https://remote.example.com/users/alice"

    setup %{scope: scope} do
      {:ok, ours} = Follows.follow(scope, @alice)

      theirs =
        insert_follow(%{
          uri: ours.uri,
          follower_uri: "https://evil.example/users/mallory",
          following_uri: scope.person.uri
        })

      %{ours: ours, theirs: theirs}
    end

    test "doesn't get in the way of its Accept or Reject", %{ours: %{id: id} = ours} do
      assert {:ok, %Follow{id: ^id}} = Follows.accept_outbound_follow(ours.uri, @alice)
      assert {:ok, %Follow{id: ^id}} = Follows.reject_outbound_follow(ours.uri, @alice)
    end

    test "can't be accepted or rejected as ours", %{ours: ours, theirs: theirs} do
      Repo.delete!(ours)

      for resolve <- [&Follows.accept_outbound_follow/2, &Follows.reject_outbound_follow/2] do
        assert {:error, :not_found} = resolve.(theirs.uri, theirs.following_uri)
      end
    end
  end

  describe "reject_outbound_follow/2" do
    test "sets rejected_at when actor matches the stored following_uri", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)

      assert is_nil(follow.rejected_at)
      assert {:ok, rejected} = Follows.reject_outbound_follow(follow.uri, target_uri)
      assert rejected.rejected_at != nil
    end

    test "ends an accepted follow until it is accepted again", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.accept_outbound_follow(follow.uri, target_uri)
      assert Follows.follower_of?(scope.person.uri, target_uri)

      {:ok, _} = Follows.reject_outbound_follow(follow.uri, target_uri)
      refute Follows.follower_of?(scope.person.uri, target_uri)
      refute Follows.followed_by_any_local?(target_uri)
      assert Follows.followed_among(scope.person.uri, [target_uri]) == MapSet.new()

      {:ok, _} = Follows.accept_outbound_follow(follow.uri, target_uri)
      assert Follows.following?(scope.person.uri, target_uri)
      assert Follows.followed_by_any_local?(target_uri)
    end

    test "returns {:error, :actor_mismatch} and leaves rejected_at untouched when actor differs",
         %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)

      assert {:error, :actor_mismatch} =
               Follows.reject_outbound_follow(
                 follow.uri,
                 "https://remote.example.com/users/mallory"
               )

      refreshed = Revix.Repo.get!(Follow, follow.id)
      assert is_nil(refreshed.rejected_at)
    end

    test "returns {:error, :not_found} for unknown follow_uri" do
      assert {:error, :not_found} =
               Follows.reject_outbound_follow(
                 "https://remote.example.com/follows/unknown",
                 "https://remote.example.com/users/alice"
               )
    end
  end

  describe "upsert_inbound_follow/1 with auto_accept: true (default)" do
    test "creates a follow with accepted_at set", %{scope: scope} do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      assert follow.origin == :remote
      assert follow.accepted_at != nil
      assert is_nil(follow.unfollowed_at)
    end

    test "enqueues a DeliverAcceptFollowWorker", %{scope: scope} do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      assert_enqueued(
        worker: Revix.Workers.DeliverAcceptFollowWorker,
        args: %{"follow_id" => follow.id, "follow_uri" => follow.uri}
      )
    end

    test "is idempotent for active follow (same uri)", %{scope: scope} do
      attrs = %{
        uri: "https://remote.example.com/follows/1",
        follower_uri: "https://remote.example.com/users/alice",
        following_uri: scope.person.uri
      }

      {:ok, first} = Follows.upsert_inbound_follow(attrs)
      {:ok, second} = Follows.upsert_inbound_follow(attrs)
      assert first.id == second.id
    end

    test "re-follows after unfollowed, sets accepted_at again", %{scope: scope} do
      attrs = %{
        uri: "https://remote.example.com/follows/1",
        follower_uri: "https://remote.example.com/users/alice",
        following_uri: scope.person.uri
      }

      {:ok, original} = Follows.upsert_inbound_follow(attrs)
      Follows.undo_inbound_follow_by_uri(attrs.follower_uri, attrs.uri)
      {:ok, refollowed} = Follows.upsert_inbound_follow(attrs)
      assert refollowed.id == original.id
      assert refollowed.accepted_at != nil
      assert is_nil(refollowed.unfollowed_at)
    end

    test "re-following under a new id revives the same follow", %{scope: scope} do
      attrs = %{
        uri: "https://remote.example.com/follows/1",
        follower_uri: "https://remote.example.com/users/alice",
        following_uri: scope.person.uri
      }

      {:ok, original} = Follows.upsert_inbound_follow(attrs)
      {:ok, _} = Follows.undo_inbound_follow_by_uri(attrs.follower_uri, attrs.uri)

      new_uri = "https://remote.example.com/follows/2"

      assert {:ok, %Follow{id: id, uri: ^new_uri}} =
               Follows.upsert_inbound_follow(%{attrs | uri: new_uri})

      assert id == original.id
      assert Follows.follower_of?(attrs.follower_uri, attrs.following_uri)

      # The follower undoes the follow by the id they last sent.
      assert {:ok, _} = Follows.undo_inbound_follow_by_uri(attrs.follower_uri, new_uri)
      refute Follows.follower_of?(attrs.follower_uri, attrs.following_uri)
    end

    # Their server lost the first follow, or we missed its Undo.
    test "an active follow sent again takes the new id", %{scope: scope} do
      original = insert_inbound(scope)
      new_uri = "https://remote.example.com/follows/2"

      assert {:ok, again} =
               Follows.upsert_inbound_follow(%{
                 uri: new_uri,
                 follower_uri: original.follower_uri,
                 following_uri: original.following_uri
               })

      assert again.id == original.id
      assert again.accepted_at == original.accepted_at
      assert Repo.get!(Follow, original.id).uri == new_uri
    end

    test "a pending follow sent again is accepted", %{scope: scope} do
      Application.put_env(:revix, :follows, auto_accept: false)
      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)
      assert %Follow{accepted_at: nil} = insert_inbound(scope)

      Application.put_env(:revix, :follows, auto_accept: true)
      assert %Follow{id: id, accepted_at: %DateTime{}} = insert_inbound(scope)
      assert %Follow{accepted_at: %DateTime{}} = Repo.get!(Follow, id)
    end

    test "someone else's use of an id doesn't block a follow", %{scope: scope} do
      theirs =
        insert_follow(%{
          uri: "tag:remote.example.com,2026:follow:1",
          follower_uri: "https://evil.example/users/mallory"
        })

      attrs = %{
        uri: theirs.uri,
        follower_uri: "https://remote.example.com/users/alice",
        following_uri: scope.person.uri
      }

      assert {:ok, first} = Follows.upsert_inbound_follow(attrs)

      # An active follow taking the id, then an ended one.
      {:ok, _} = Follows.upsert_inbound_follow(%{attrs | uri: "urn:follow:2"})
      assert {:ok, %Follow{uri: uri}} = Follows.upsert_inbound_follow(attrs)
      assert uri == theirs.uri

      {:ok, _} = Follows.upsert_inbound_follow(%{attrs | uri: "urn:follow:3"})
      {:ok, _} = Follows.undo_inbound_follow(attrs.follower_uri, attrs.following_uri)
      assert {:ok, revived} = Follows.upsert_inbound_follow(attrs)
      assert revived.id == first.id

      # Undoing ours leaves theirs.
      assert {:ok, [%Follow{id: id}]} =
               Follows.undo_inbound_follow_by_uri(attrs.follower_uri, attrs.uri)

      assert id == first.id
      assert Repo.get!(Follow, theirs.id).unfollowed_at == nil
    end

    test "an id can be reused for another person", %{scope: scope} do
      first = insert_inbound(scope)
      {:ok, _} = Follows.undo_inbound_follow_by_uri(first.follower_uri, first.uri)
      carol = person_fixture().uri

      assert {:ok, second} =
               Follows.upsert_inbound_follow(%{
                 uri: first.uri,
                 follower_uri: first.follower_uri,
                 following_uri: carol
               })

      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get!(Follow, first.id)
      assert Follows.follower_of?(first.follower_uri, carol)

      assert_enqueued(
        worker: Revix.Workers.DeliverAcceptFollowWorker,
        args: %{"follow_id" => second.id}
      )
    end

    test "an empty id is refused, new or repeated", %{scope: scope} do
      attrs = %{
        uri: "",
        follower_uri: "https://remote.example.com/users/alice",
        following_uri: scope.person.uri
      }

      assert {:error, %Ecto.Changeset{}} = Follows.upsert_inbound_follow(attrs)
      follow = insert_inbound(scope)
      assert {:error, %Ecto.Changeset{}} = Follows.upsert_inbound_follow(attrs)
      assert Repo.get!(Follow, follow.id).uri == follow.uri
    end

    test "broadcasts :follows_updated", %{scope: scope} do
      Follows.subscribe_to_follows(scope.person.uri)
      insert_inbound(scope)

      assert_received :follows_updated
    end

    test "a follow reusing someone else's id can't revive theirs", %{scope: scope} do
      attrs = %{
        uri: "https://remote.example.com/follows/1",
        follower_uri: "https://remote.example.com/users/alice",
        following_uri: scope.person.uri
      }

      {:ok, original} = Follows.upsert_inbound_follow(attrs)
      {:ok, _} = Follows.undo_inbound_follow_by_uri(attrs.follower_uri, attrs.uri)

      assert {:ok, theirs} =
               Follows.upsert_inbound_follow(%{
                 attrs
                 | follower_uri: "https://evil.example/users/mallory"
               })

      assert theirs.id != original.id
      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get!(Follow, original.id)
    end
  end

  describe "upsert_inbound_follow/1 with auto_accept: false" do
    setup do
      Application.put_env(:revix, :follows, auto_accept: false)
      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)
      :ok
    end

    test "creates a follow with accepted_at nil (pending)", %{scope: scope} do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/2",
          follower_uri: "https://remote.example.com/users/bob",
          following_uri: scope.person.uri
        })

      assert is_nil(follow.accepted_at)
    end

    test "broadcasts :follows_updated", %{scope: scope} do
      Follows.subscribe_to_follows(scope.person.uri)
      insert_inbound(scope)

      assert_received :follows_updated
    end

    test "a repeated follow stays accepted", %{scope: scope} do
      {:ok, _} = Follows.accept_follow(scope, insert_inbound(scope).id)

      assert %Follow{accepted_at: %DateTime{}} = insert_inbound(scope)
      assert Follows.follower_of?("https://remote.example.com/users/alice", scope.person.uri)
    end

    test "an accepted follow sent again gets another Accept", %{scope: scope} do
      follow = insert_inbound(scope)
      {:ok, _} = Follows.accept_follow(scope, follow.id)

      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "urn:follow:2",
          follower_uri: follow.follower_uri,
          following_uri: follow.following_uri
        })

      assert_enqueued(
        worker: Revix.Workers.DeliverAcceptFollowWorker,
        args: %{"follow_id" => follow.id, "follow_uri" => "urn:follow:2"}
      )
    end

    test "does not enqueue a DeliverAcceptFollowWorker", %{scope: scope} do
      {:ok, _follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/2",
          follower_uri: "https://remote.example.com/users/bob",
          following_uri: scope.person.uri
        })

      refute_enqueued(worker: Revix.Workers.DeliverAcceptFollowWorker)
    end
  end

  describe "undo_inbound_follow_by_uri/2" do
    test "sets unfollowed_at on an active follow", %{scope: scope} do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      assert {:ok, [undone]} = Follows.undo_inbound_follow_by_uri(follow.follower_uri, follow.uri)
      assert undone.unfollowed_at != nil
    end

    test "returns {:error, :not_found} for unknown URI" do
      assert {:error, :not_found} =
               Follows.undo_inbound_follow_by_uri(
                 "https://remote.example.com/users/alice",
                 "https://remote.example.com/follows/unknown"
               )
    end
  end

  describe "undo_inbound_follow_by_uri/3 with an id used for two people" do
    setup %{scope: scope} do
      bob = insert_inbound(scope)

      {:ok, carol} =
        Follows.upsert_inbound_follow(%{
          uri: bob.uri,
          follower_uri: bob.follower_uri,
          following_uri: person_fixture().uri
        })

      for follow <- [bob, carol], do: Follows.subscribe_to_follows(follow.following_uri)
      %{bob: bob, carol: carol}
    end

    test "ends only the follow of the person named", %{bob: bob, carol: carol} do
      assert {:ok, [%Follow{id: id}]} =
               Follows.undo_inbound_follow_by_uri(bob.follower_uri, bob.uri, carol.following_uri)

      assert id == carol.id
      assert %Follow{unfollowed_at: nil} = Repo.get!(Follow, bob.id)
      assert_received :follows_updated
      refute_received :follows_updated
    end

    test "ends both when nobody is named", %{bob: bob, carol: carol} do
      assert {:ok, ended} = Follows.undo_inbound_follow_by_uri(bob.follower_uri, bob.uri)

      assert Enum.sort(Enum.map(ended, & &1.id)) == Enum.sort([bob.id, carol.id])
      assert Enum.all?(ended, & &1.unfollowed_at)
      assert_received :follows_updated
      assert_received :follows_updated
    end

    test "ends the other when one has ended already", %{bob: bob, carol: carol} do
      {:ok, _} = Follows.undo_inbound_follow(bob.follower_uri, bob.following_uri)

      assert {:ok, [%Follow{id: id}]} =
               Follows.undo_inbound_follow_by_uri(bob.follower_uri, bob.uri)

      assert id == carol.id
    end
  end

  describe "undo_inbound_follow_by_uri/3 with an id that isn't stored" do
    @alice_uri "https://remote.example.com/users/alice"

    defp undo_unstored(scope, n) do
      Follows.undo_inbound_follow_by_uri(@alice_uri, "urn:old:#{n}", scope.person.uri)
    end

    test "leaves the newer follow active", %{scope: scope} do
      follow = insert_inbound(scope)

      assert {:error, :not_found} = undo_unstored(scope, 1)

      assert %Follow{unfollowed_at: nil, undone_uris: ["urn:old:1"]} =
               Repo.get!(Follow, follow.id)
    end

    defp age(follow, fields) do
      day_ago = DateTime.add(DateTime.utc_now(:second), -1, :day)
      Repo.update!(Ecto.Changeset.change(follow, Map.new(fields, &{&1, day_ago})))
    end

    test "ends a follow accepted a day ago", %{scope: scope} do
      follow = scope |> insert_inbound() |> age([:accepted_at])
      Follows.subscribe_to_follows(scope.person.uri)

      assert {:ok, [%Follow{unfollowed_at: %DateTime{}}]} = undo_unstored(scope, 1)
      assert_received :follows_updated
      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get!(Follow, follow.id)
    end

    test "leaves a day-old follow active when the Undo is sent again", %{scope: scope} do
      follow = insert_inbound(scope)
      assert {:error, :not_found} = undo_unstored(scope, 1)
      age(follow, [:accepted_at])

      assert {:error, :not_found} = undo_unstored(scope, 1)
      assert %Follow{unfollowed_at: nil} = Repo.get!(Follow, follow.id)
    end

    test "leaves a new follow active though the pair is old", %{scope: scope} do
      follow = scope |> insert_inbound() |> age([:accepted_at, :inserted_at])
      {:ok, _} = Follows.undo_inbound_follow(follow.follower_uri, follow.following_uri)
      insert_inbound(scope)

      assert {:error, :not_found} = undo_unstored(scope, 1)

      # Waiting to be accepted, so without that time.
      Repo.update!(Ecto.Changeset.change(Repo.get!(Follow, follow.id), accepted_at: nil))
      assert {:error, :not_found} = undo_unstored(scope, 2)
      assert %Follow{unfollowed_at: nil} = Repo.get!(Follow, follow.id)
    end

    test "doesn't end a follow again", %{scope: scope} do
      follow = scope |> insert_inbound() |> age([:accepted_at])
      {:ok, [%{unfollowed_at: at}]} = undo_unstored(scope, 1)

      assert {:error, :not_found} = undo_unstored(scope, 2)

      assert %Follow{unfollowed_at: ^at, undone_uris: ["urn:old:2"]} =
               Repo.get!(Follow, follow.id)
    end

    test "a late Follow with the undone id changes nothing", %{scope: scope} do
      follow = insert_inbound(scope)
      undo_unstored(scope, 1)
      Repo.delete_all(Oban.Job)
      Follows.subscribe_to_follows(scope.person.uri)

      assert {:ok, %Follow{id: id}} =
               Follows.upsert_inbound_follow(%{
                 uri: "urn:old:1",
                 follower_uri: @alice_uri,
                 following_uri: scope.person.uri
               })

      assert id == follow.id
      assert Repo.get!(Follow, id).uri == follow.uri
      refute_enqueued(worker: Revix.Workers.DeliverAcceptFollowWorker)
      refute_received :follows_updated

      # So the Undo of the newer one still ends it.
      assert {:ok, _} =
               Follows.undo_inbound_follow_by_uri(@alice_uri, follow.uri, scope.person.uri)
    end

    test "a late Follow with the undone id doesn't revive an ended follow", %{scope: scope} do
      follow = insert_inbound(scope)
      {:ok, _} = Follows.undo_inbound_follow_by_uri(@alice_uri, follow.uri)
      undo_unstored(scope, 1)

      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "urn:old:1",
          follower_uri: @alice_uri,
          following_uri: scope.person.uri
        })

      assert %Follow{unfollowed_at: %DateTime{}} = Repo.get!(Follow, follow.id)
    end

    test "finds nothing when the pair has no follow", %{scope: scope} do
      assert {:error, :not_found} = undo_unstored(scope, 1)
    end

    test "a repeated Undo of the stored id doesn't retire it", %{scope: scope} do
      follow = insert_inbound(scope)

      undo = fn ->
        Follows.undo_inbound_follow_by_uri(@alice_uri, follow.uri, scope.person.uri)
      end

      assert {:ok, _} = undo.()
      assert {:error, :not_found} = undo.()
      assert Repo.get!(Follow, follow.id).undone_uris == []

      # Some servers follow again under the same id.
      assert %Follow{unfollowed_at: nil} = insert_inbound(scope)
    end

    test "keeps the 20 newest ids, each once", %{scope: scope} do
      follow = insert_inbound(scope)
      for n <- 1..21, do: undo_unstored(scope, n)
      undo_unstored(scope, 5)

      assert Repo.get!(Follow, follow.id).undone_uris ==
               Enum.map([5 | Enum.to_list(21..6//-1) ++ [4, 3, 2]], &"urn:old:#{&1}")
    end
  end

  describe "Follows and Undos arriving out of order" do
    defp follow_as(scope, n) do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "urn:follow:#{n}",
          follower_uri: @alice_uri,
          following_uri: scope.person.uri
        })

      follow
    end

    defp undo_as(scope, n),
      do: Follows.undo_inbound_follow_by_uri(@alice_uri, "urn:follow:#{n}", scope.person.uri)

    defp undo_bare(n), do: Follows.undo_inbound_follow_by_uri(@alice_uri, "urn:follow:#{n}")

    defp following?(scope), do: Follows.follower_of?(@alice_uri, scope.person.uri)

    test "an older Follow and its Undo leave the newer follow", %{scope: scope} do
      newer = follow_as(scope, 2)
      follow_as(scope, 1)
      Repo.delete_all(Oban.Job)
      Follows.subscribe_to_follows(scope.person.uri)

      assert {:error, :not_found} = undo_as(scope, 1)

      assert %Follow{uri: "urn:follow:2", unfollowed_at: nil, accepted_at: accepted_at} =
               Repo.get!(Follow, newer.id)

      assert accepted_at == newer.accepted_at
      refute_enqueued(worker: Revix.Workers.DeliverAcceptFollowWorker)
      refute_received :follows_updated

      # A repeated Follow /1 is stale now, and Undo /2 is a real unfollow.
      assert %Follow{uri: "urn:follow:2"} = follow_as(scope, 1)
      assert {:ok, [_]} = undo_as(scope, 2)
      refute following?(scope)
    end

    test "the follow ends once both ids are undone, in either order", %{scope: scope} do
      for [first, second] <- [[1, 2], [4, 3]] do
        {older, newer} = Enum.min_max([first, second])
        follow_as(scope, older)
        follow_as(scope, newer)

        assert {:error, :not_found} = undo_bare(first)
        assert following?(scope)
        assert {:ok, [_]} = undo_bare(second)
        refute following?(scope)
      end
    end

    test "an unknown bare id is not remembered", %{scope: scope} do
      follow = follow_as(scope, 1)

      assert {:error, :not_found} = undo_bare(2)
      assert Repo.get!(Follow, follow.id).undone_uris == []
    end

    test "an unfollow a day after the last re-follow ends it", %{scope: scope} do
      follow_as(scope, 1)
      follow = follow_as(scope, 2)
      day_ago = DateTime.add(DateTime.utc_now(:second), -1, :day)
      Repo.update!(Ecto.Changeset.change(follow, uri_replaced_at: day_ago))

      assert {:ok, [_]} = undo_as(scope, 2)
      refute following?(scope)
    end

    test "ids from before an unfollow don't count", %{scope: scope} do
      follow_as(scope, 1)
      follow_as(scope, 2)
      {:ok, _} = Follows.undo_inbound_follow(@alice_uri, scope.person.uri)
      follow_as(scope, 3)

      assert {:ok, [_]} = undo_as(scope, 3)
      refute following?(scope)
    end
  end

  describe "undo_inbound_follow_by_uri/2 for someone else's follow" do
    test "leaves it active and finds nothing", %{scope: scope} do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/2",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      assert {:error, :not_found} =
               Follows.undo_inbound_follow_by_uri("https://evil.example/users/m", follow.uri)

      assert %Follow{unfollowed_at: nil} = Repo.get!(Follow, follow.id)
    end
  end

  describe "undo_inbound_follow/2 by pair" do
    test "sets unfollowed_at by follower/following pair", %{scope: scope} do
      follower_uri = "https://remote.example.com/users/alice"

      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: follower_uri,
          following_uri: scope.person.uri
        })

      assert {:ok, [undone]} = Follows.undo_inbound_follow(follower_uri, scope.person.uri)
      assert undone.unfollowed_at != nil
    end

    test "returns {:error, :not_found} for unknown pair" do
      assert {:error, :not_found} =
               Follows.undo_inbound_follow(
                 "https://remote.example.com/users/nobody",
                 "https://local.example.com/people/nobody"
               )
    end
  end

  describe "get_followers_for_person/2" do
    test "returns accepted+active followers", %{scope: scope} do
      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      followers = Follows.get_followers_for_person(scope.person.uri)
      assert length(followers) == 1
    end

    test "excludes pending followers (auto_accept: false)", %{scope: scope} do
      Application.put_env(:revix, :follows, auto_accept: false)

      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)

      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      assert Follows.get_followers_for_person(scope.person.uri) == []
    end

    test "excludes unfollowed", %{scope: scope} do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      Follows.undo_inbound_follow_by_uri(follow.follower_uri, follow.uri)
      assert Follows.get_followers_for_person(scope.person.uri) == []
    end
  end

  describe "get_following_for_person/2" do
    test "returns active follows", %{scope: scope} do
      {:ok, _} = Follows.follow(scope, "https://remote.example.com/users/alice")
      following = Follows.get_following_for_person(scope.person.uri)
      assert length(following) == 1
    end

    test "excludes unfollowed", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, _} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.unfollow(scope, target_uri)
      assert Follows.get_following_for_person(scope.person.uri) == []
    end

    test "excludes rejected", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.reject_outbound_follow(follow.uri, target_uri)
      assert Follows.get_following_for_person(scope.person.uri) == []
    end
  end

  describe "get_pending_followers_for_person/1" do
    test "returns followers with nil accepted_at and nil unfollowed_at", %{scope: scope} do
      Application.put_env(:revix, :follows, auto_accept: false)
      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)

      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      pending = Follows.get_pending_followers_for_person(scope.person.uri)
      assert length(pending) == 1
    end

    test "excludes accepted followers", %{scope: scope} do
      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      assert Follows.get_pending_followers_for_person(scope.person.uri) == []
    end
  end

  describe "follower_of?/2" do
    test "returns true for accepted+active follow", %{scope: scope} do
      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      assert Follows.follower_of?("https://remote.example.com/users/alice", scope.person.uri)
    end

    test "returns false for nil follower" do
      assert Follows.follower_of?(nil, "https://example.com/users/bob") == false
    end

    test "returns false for pending follow (auto_accept: false)", %{scope: scope} do
      Application.put_env(:revix, :follows, auto_accept: false)
      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)

      {:ok, _} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      refute Follows.follower_of?("https://remote.example.com/users/alice", scope.person.uri)
    end

    test "returns false after unfollowing", %{scope: scope} do
      {:ok, follow} =
        Follows.upsert_inbound_follow(%{
          uri: "https://remote.example.com/follows/1",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: scope.person.uri
        })

      Follows.undo_inbound_follow_by_uri(follow.follower_uri, follow.uri)
      refute Follows.follower_of?("https://remote.example.com/users/alice", scope.person.uri)
    end
  end

  describe "following?/2" do
    test "returns true for active follow", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, _} = Follows.follow(scope, target_uri)
      assert Follows.following?(scope.person.uri, target_uri)
    end

    test "returns false for nil follower" do
      assert Follows.following?(nil, "https://example.com/users/alice") == false
    end

    test "returns false after unfollowing", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, _} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.unfollow(scope, target_uri)
      refute Follows.following?(scope.person.uri, target_uri)
    end

    test "returns false after rejection", %{scope: scope} do
      target_uri = "https://remote.example.com/users/alice"
      {:ok, follow} = Follows.follow(scope, target_uri)
      {:ok, _} = Follows.reject_outbound_follow(follow.uri, target_uri)
      refute Follows.following?(scope.person.uri, target_uri)
    end
  end

  defp token(uri), do: uri |> URI.parse() |> Map.fetch!(:path) |> Path.basename()

  defp insert_follow(attrs) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(
      Map.merge(
        %{
          uri: "https://remote.example.com/follows/#{id}",
          follower_uri: "https://remote.example.com/users/alice",
          following_uri: "https://revix.example/people/bob",
          origin: :remote
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp insert_inbound(scope) do
    {:ok, follow} =
      Follows.upsert_inbound_follow(%{
        uri: "https://remote.example.com/follows/1",
        follower_uri: "https://remote.example.com/users/alice",
        following_uri: scope.person.uri
      })

    follow
  end

  describe "with other people's follows around" do
    @carol "https://remote.example.com/users/carol"
    @bob "https://revix.example/people/bob"
    @dan "https://revix.example/people/dan"

    setup do
      now = DateTime.utc_now(:second)
      # Alice follows Bob and Carol follows Dan, but not the other way around.
      ours =
        insert_follow(%{
          follower_uri: @alice,
          following_uri: @bob,
          origin: :local,
          accepted_at: now
        })

      insert_follow(%{follower_uri: @carol, following_uri: @dan, accepted_at: now})
      %{ours: ours}
    end

    test "follower_of?/2 and following?/2 need both ends to match" do
      for check <- [&Follows.follower_of?/2, &Follows.following?/2] do
        assert check.(@alice, @bob)
        refute check.(@alice, @dan)
        refute check.(@carol, @bob)
      end
    end

    test "undo_inbound_follow/2 leaves a follow with one matching end alone", %{ours: ours} do
      assert {:error, :not_found} = Follows.undo_inbound_follow(@alice, @dan)
      assert {:error, :not_found} = Follows.undo_inbound_follow(@carol, @bob)
      assert Repo.get!(Follow, ours.id).unfollowed_at == nil
    end

    test "accept_outbound_follow/2 finds the follow by its URI", %{ours: ours} do
      assert {:ok, %Follow{id: id}} = Follows.accept_outbound_follow(ours.uri, @bob)
      assert id == ours.id
    end
  end

  describe "followed_by_any_local?/1" do
    @followed "https://remote.example.com/users/followed"

    test "is true only for someone a local person follows now", %{scope: scope} do
      follow =
        insert_follow(%{
          origin: :local,
          follower_uri: scope.person.uri,
          following_uri: @followed
        })

      assert Follows.followed_by_any_local?(@followed)
      refute Follows.followed_by_any_local?("https://remote.example.com/users/other")

      follow |> Follow.unfollow_changeset() |> Repo.update!()
      refute Follows.followed_by_any_local?(@followed)
    end

    test "ignores remote followers" do
      {:ok, alice} =
        Revix.Federation.Actors.get_or_fetch_person_by_uri(
          "https://remote.example.com/users/alice"
        )

      insert_follow(%{follower_uri: alice.uri, following_uri: @followed})
      refute Follows.followed_by_any_local?(@followed)
    end
  end

  describe "follow list order" do
    test "is newest first", %{scope: scope} do
      uri = scope.person.uri
      at = fn day -> DateTime.new!(Date.new!(2026, 1, day), ~T[00:00:00]) end

      dated = fn attrs, day ->
        follow = insert_follow(attrs)
        follow |> Ecto.Changeset.change(inserted_at: at.(day)) |> Repo.update!()
        follow.id
      end

      other = &"https://remote.example.com/users/#{&1}"

      for {list, attrs} <- [
            {&Follows.get_followers_for_person/1,
             &%{follower_uri: other.("a#{&1}"), following_uri: uri, accepted_at: at.(1)}},
            {&Follows.get_pending_followers_for_person/1,
             &%{follower_uri: other.("b#{&1}"), following_uri: uri}},
            {&Follows.get_following_for_person/1,
             &%{follower_uri: uri, following_uri: other.("c#{&1}")}}
          ] do
        old = dated.(attrs.(1), 2)
        new = dated.(attrs.(2), 3)
        assert Enum.map(list.(uri), & &1.id) == [new, old]
      end
    end
  end

  describe "get_local_follow/1" do
    test "returns a local follow by id", %{scope: scope} do
      {:ok, follow} = Follows.follow(scope, "https://remote.example.com/users/alice")

      assert {:ok, %Follow{id: id}} = Follows.get_local_follow(follow.id)
      assert id == follow.id
    end

    test "returns :not_found for a remote follow, even one claiming a local URI" do
      follow =
        insert_follow(%{
          uri: Revix.URLs.follow_uri("SpOoF111111"),
          accepted_at: DateTime.utc_now(:second)
        })

      assert follow.origin == :remote
      assert {:error, :not_found} = Follows.get_local_follow("SpOoF111111")
    end

    test "returns :not_found for an unknown id" do
      assert {:error, :not_found} = Follows.get_local_follow("11111111111")
    end

    test "returns :not_found for a malformed id" do
      assert {:error, :not_found} = Follows.get_local_follow("not-valid")
    end
  end

  describe "get_accepted_inbound_follow/1" do
    test "returns an accepted remote follow by id" do
      follow = insert_follow(%{accepted_at: DateTime.utc_now(:second)})

      assert {:ok, %Follow{id: id}} = Follows.get_accepted_inbound_follow(follow.id)
      assert id == follow.id
    end

    test "returns :not_found for a remote follow not yet accepted" do
      follow = insert_follow(%{})

      assert {:error, :not_found} = Follows.get_accepted_inbound_follow(follow.id)
    end

    test "returns :not_found for an accepted local follow" do
      follow = insert_follow(%{origin: :local, accepted_at: DateTime.utc_now(:second)})

      assert {:error, :not_found} = Follows.get_accepted_inbound_follow(follow.id)
    end

    test "returns :not_found for an unknown id" do
      assert {:error, :not_found} = Follows.get_accepted_inbound_follow("11111111111")
    end

    test "returns :not_found for a malformed id" do
      assert {:error, :not_found} = Follows.get_accepted_inbound_follow("not-valid")
    end
  end
end
