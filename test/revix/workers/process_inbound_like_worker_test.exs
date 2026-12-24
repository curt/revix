defmodule Revix.Workers.ProcessInboundLikeWorkerTest do
  use Revix.DataCase, async: true

  alias Revix.Entries
  alias Revix.Likes.Like
  alias Revix.Workers.ProcessInboundLikeWorker

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures

  @actor_uri "https://remote.example.com/users/alice"
  @object_uri "https://example.com/entries/abc123"
  @like_uri "https://remote.example.com/users/alice/likes/xyz789"

  defp base_activity do
    %{
      "type" => "Like",
      "id" => @like_uri,
      "actor" => @actor_uri,
      "object" => @object_uri
    }
  end

  describe "perform/1" do
    test "creates a remote Like record from a valid activity" do
      person = person_fixture()

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => base_activity(),
                 "person_id" => person.id
               })

      like = Repo.get_by!(Like, like_uri: @like_uri)
      assert like.author_uri == @actor_uri
      assert like.object_uri == @object_uri
      assert like.origin == :remote
      assert like.published_tz == "UTC"
      assert is_nil(like.unliked_at)
    end

    test "generates a like_uri when the activity has no id" do
      person = person_fixture()

      activity = Map.delete(base_activity(), "id")

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      like = Repo.one!(from l in Like, where: l.author_uri == ^@actor_uri)
      assert String.starts_with?(like.like_uri, "tag:")
    end

    test "is idempotent when the same author_uri/object_uri already exists" do
      person = person_fixture()

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => base_activity(),
                 "person_id" => person.id
               })

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => base_activity(),
                 "person_id" => person.id
               })

      assert Repo.aggregate(from(l in Like, where: l.author_uri == ^@actor_uri), :count) == 1
    end

    test "announces nothing for a like undone before it arrived" do
      person = person_fixture()
      checkin = checkin_fixture()

      like = fn id ->
        perform_job(ProcessInboundLikeWorker, %{
          "activity" => %{base_activity() | "id" => id, "object" => checkin.uri},
          "person_id" => person.id
        })
      end

      assert :ok = like.(@like_uri)
      Revix.Likes.Inbound.undo_like_by_uri(@actor_uri, "urn:like:old", checkin.uri)
      Entries.subscribe_to_context(checkin.context)

      assert :ok = like.("urn:like:old")
      refute_received {:entry_liked, _, _}
      assert Repo.get_by!(Like, author_uri: @actor_uri).like_uri == @like_uri
    end

    test "stores a like whose id another actor already used" do
      person = person_fixture()

      # First insert succeeds
      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => base_activity(),
                 "person_id" => person.id
               })

      duplicate_activity = %{
        "type" => "Like",
        "id" => @like_uri,
        "actor" => "https://remote.example.com/users/bob",
        "object" => "https://example.com/entries/other"
      }

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => duplicate_activity,
                 "person_id" => person.id
               })

      assert Repo.aggregate(from(l in Like, where: l.like_uri == ^@like_uri), :count) == 2
    end

    test "ignores an id the same actor used for another like" do
      person = person_fixture()

      for object <- [base_activity()["object"], "https://example.com/entries/other"] do
        assert :ok =
                 perform_job(ProcessInboundLikeWorker, %{
                   "activity" => %{base_activity() | "object" => object},
                   "person_id" => person.id
                 })
      end

      assert Repo.aggregate(Like, :count) == 1
    end

    test "re-likes after an unlike: clears unliked_at" do
      person = person_fixture()

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => base_activity(),
                 "person_id" => person.id
               })

      like = Repo.get_by!(Like, like_uri: @like_uri)
      Repo.update!(Like.unlike_changeset(like))

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => base_activity(),
                 "person_id" => person.id
               })

      re_liked = Repo.get!(Like, like.id)
      assert is_nil(re_liked.unliked_at)
      assert Repo.aggregate(from(l in Like, where: l.author_uri == ^@actor_uri), :count) == 1
    end

    test "broadcasts :entry_liked when the liked object is a local entry" do
      person = person_fixture()
      checkin = checkin_fixture()

      activity = %{
        "type" => "Like",
        "id" => @like_uri,
        "actor" => @actor_uri,
        "object" => checkin.uri
      }

      Entries.subscribe_to_context(checkin.context)

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      checkin_uri = checkin.uri
      assert_received {:entry_liked, ^checkin_uri, @actor_uri}
    end

    test "broadcasts :entry_liked on the root checkin topic when the liked object is a comment" do
      person = person_fixture()
      scope = person_scope_fixture()
      checkin = checkin_fixture()
      comment = comment_fixture(scope, checkin)

      activity = %{
        "type" => "Like",
        "id" => @like_uri,
        "actor" => @actor_uri,
        "object" => comment.uri
      }

      Entries.subscribe_to_context(checkin.context)

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      comment_uri = comment.uri
      assert_received {:entry_liked, ^comment_uri, @actor_uri}
    end

    test "does not broadcast when the liked object is not a local entry" do
      person = person_fixture()

      Entries.subscribe_to_context(@object_uri)

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => base_activity(),
                 "person_id" => person.id
               })

      refute_received {:entry_liked, _, _}
    end

    test "returns error when object is missing" do
      person = person_fixture()

      activity = Map.delete(base_activity(), "object")

      assert {:error, :invalid_activity} =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })
    end

    test "returns error when object is not a string" do
      person = person_fixture()

      activity = Map.put(base_activity(), "object", %{"id" => @object_uri})

      assert {:error, :invalid_activity} =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })
    end

    test "normalizes a local display URL to the entry's canonical URI" do
      person = person_fixture()
      checkin = checkin_fixture()

      activity = %{
        "type" => "Like",
        "id" => @like_uri,
        "actor" => @actor_uri,
        "object" => checkin.url
      }

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      like = Repo.get_by!(Like, like_uri: @like_uri)
      assert like.object_uri == checkin.uri
    end

    test "stores a like of a localized page under the entry's URI" do
      checkin = checkin_fixture()
      page = "http://localhost/fr/checkins/#{checkin.id}/some-place"

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => %{base_activity() | "object" => page},
                 "person_id" => person_fixture().id
               })

      assert Repo.get_by!(Like, like_uri: @like_uri).object_uri == checkin.uri
    end

    test "broadcasts :entry_liked when the liked object is given as a local display URL" do
      person = person_fixture()
      checkin = checkin_fixture()

      activity = %{
        "type" => "Like",
        "id" => @like_uri,
        "actor" => @actor_uri,
        "object" => checkin.url
      }

      Entries.subscribe_to_context(checkin.context)

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      checkin_uri = checkin.uri
      assert_received {:entry_liked, ^checkin_uri, @actor_uri}
    end

    test "broadcasts {:like_created, like} on the 'feed' topic after a successful like" do
      person = person_fixture()
      checkin = checkin_fixture()

      activity = %{
        "type" => "Like",
        "id" => @like_uri,
        "actor" => @actor_uri,
        "object" => checkin.uri
      }

      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")

      assert :ok =
               perform_job(ProcessInboundLikeWorker, %{
                 "activity" => activity,
                 "person_id" => person.id
               })

      object_uri = checkin.uri
      assert_received {:like_created, %{object_uri: ^object_uri} = received_like}
      assert received_like.author_uri == @actor_uri
    end
  end
end
