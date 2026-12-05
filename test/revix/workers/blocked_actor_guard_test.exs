defmodule Revix.Workers.BlockedActorGuardTest do
  # Activities queued before their actor was blocked are dropped when they run.
  use Revix.DataCase, async: false

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures

  alias Revix.Entries.Entry
  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.Pings.Ping
  alias Revix.Workers.BlockedActorGuard

  alias Revix.Workers.{
    ProcessInboundCreateNoteWorker,
    ProcessInboundFollowWorker,
    ProcessInboundLikeWorker,
    ProcessInboundPingWorker,
    ProcessInboundUpdateNoteWorker
  }

  @actor_uri "https://blocked.test/users/eve"

  setup do
    {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "blocked.test"})
    %{person: person_fixture()}
  end

  defp note_activity(type, in_reply_to) do
    %{
      "type" => type,
      "id" => "#{@actor_uri}/activities/#{type}",
      "actor" => @actor_uri,
      "object" => %{
        "type" => "Note",
        "id" => "#{@actor_uri}/notes/1",
        "content" => "<p>Hi</p>",
        "inReplyTo" => in_reply_to
      }
    }
  end

  defp job_args(activity, person), do: %{"activity" => activity, "person_id" => person.id}

  describe "unless_blocked/2" do
    test "runs the function for an unblocked actor" do
      job = %Oban.Job{args: %{"activity" => %{"actor" => "https://ok.test/users/a"}}}
      assert BlockedActorGuard.unless_blocked(job, fn ^job -> :ran end) == :ran
    end

    test "returns :ok without running the function for a blocked actor" do
      job = %Oban.Job{args: %{"activity" => %{"actor" => @actor_uri}}}
      assert BlockedActorGuard.unless_blocked(job, fn _ -> flunk("ran") end) == :ok
    end

    test "runs the function when the job has no actor" do
      job = %Oban.Job{args: %{}}
      assert BlockedActorGuard.unless_blocked(job, fn ^job -> :ran end) == :ran
    end
  end

  test "Create drops a blocked actor's reply to a local entry", %{person: person} do
    checkin = checkin_fixture()

    assert :ok =
             perform_job(
               ProcessInboundCreateNoteWorker,
               job_args(note_activity("Create", checkin.uri), person)
             )

    refute Repo.get_by(Entry, author_uri: @actor_uri)
  end

  test "Update drops a blocked actor's note", %{person: person} do
    checkin = checkin_fixture()

    assert :ok =
             perform_job(
               ProcessInboundUpdateNoteWorker,
               job_args(note_activity("Update", checkin.uri), person)
             )

    refute Repo.get_by(Entry, author_uri: @actor_uri)
  end

  test "Like drops a blocked actor's like", %{person: person} do
    checkin = checkin_fixture()

    activity = %{
      "type" => "Like",
      "id" => "#{@actor_uri}/likes/1",
      "actor" => @actor_uri,
      "object" => checkin.uri
    }

    assert :ok = perform_job(ProcessInboundLikeWorker, job_args(activity, person))
    refute Repo.get_by(Like, author_uri: @actor_uri)
  end

  test "Follow drops a blocked actor's follow", %{person: person} do
    activity = %{
      "type" => "Follow",
      "id" => "#{@actor_uri}/follows/1",
      "actor" => @actor_uri,
      "object" => person.uri
    }

    assert :ok = perform_job(ProcessInboundFollowWorker, job_args(activity, person))
    refute Repo.get_by(Follow, follower_uri: @actor_uri)
  end

  test "Ping drops a blocked actor's ping", %{person: person} do
    {:ok, owner} = Revix.People.set_person_role(person, :owner)

    activity = %{"type" => "Ping", "id" => "#{@actor_uri}/ping/1", "actor" => @actor_uri}

    assert :ok = perform_job(ProcessInboundPingWorker, job_args(activity, owner))
    refute Repo.get_by(Ping, actor_uri: @actor_uri)
  end
end
