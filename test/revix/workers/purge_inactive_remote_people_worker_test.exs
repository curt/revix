defmodule Revix.Workers.PurgeInactiveRemotePeopleWorkerTest do
  use Revix.DataCase, async: true

  import Ecto.Query
  import Revix.PeopleFixtures

  alias Revix.Entries.Entry
  alias Revix.EntryPeople.EntryPerson
  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.People.Person
  alias Revix.Pings.Ping
  alias Revix.Workers.PurgeInactiveRemotePeopleWorker

  defp unique_remote_uri,
    do: "https://remote.example.com/users/#{System.unique_integer([:positive])}"

  defp create_remote_person do
    {:ok, person} = Revix.Federation.Actors.upsert_remote_person(%{uri: unique_remote_uri()})
    person
  end

  defp backdate_person(person, hours_ago) do
    past = DateTime.add(DateTime.utc_now(), -hours_ago * 3_600, :second)
    Repo.update_all(from(p in Person, where: p.id == ^person.id), set: [inserted_at: past])
  end

  defp insert_entry(author_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()
    now = DateTime.utc_now(:second)

    Repo.insert!(%Entry{
      id: id,
      uri: "https://remote.example.com/notes/#{id}",
      url: "https://remote.example.com/notes/#{id}",
      type: :note,
      origin: :remote,
      author_uri: author_uri,
      published_at_utc: now,
      published_at_local: DateTime.to_naive(now),
      published_tz: "UTC"
    })
  end

  defp insert_like(author_uri, opts \\ []) do
    id = Revix.Ecto.Base58Id.autogenerate()
    now = DateTime.utc_now(:second)

    Repo.insert!(%Like{
      id: id,
      like_uri: "https://remote.example.com/likes/#{id}",
      author_uri: author_uri,
      object_uri: "https://example.com/entries/some-entry",
      origin: :remote,
      published_at_utc: now,
      published_at_local: DateTime.to_naive(now),
      published_tz: "UTC",
      unliked_at: Keyword.get(opts, :unliked_at)
    })
  end

  defp insert_like_on(author_uri, object_uri) do
    author_uri
    |> insert_like()
    |> Ecto.Changeset.change(object_uri: object_uri)
    |> Repo.update!()
  end

  defp insert_entry_person(person_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    Repo.insert!(%EntryPerson{
      id: id,
      entry_uri: "https://example.com/entries/some-entry",
      person_uri: person_uri,
      type: :companion,
      origin: :remote
    })
  end

  defp insert_ping(actor_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    Repo.insert!(%Ping{
      id: id,
      uri: "https://remote.example.com/pings/#{id}",
      type: :ping,
      direction: :inbound,
      actor_uri: actor_uri,
      target_uri: "https://localhost:4000/people/somelocalperson",
      status: :delivered
    })
  end

  describe "perform/1" do
    test "deletes old remote person with no activity" do
      person = create_remote_person()
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      refute Repo.get(Person, person.id)
    end

    test "does not delete old remote person who authored an entry" do
      person = create_remote_person()
      insert_entry(person.uri)
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete old remote person who authored a tag" do
      person = create_remote_person()
      Revix.TagsFixtures.tag_fixture(%{author_uri: person.uri, origin: :remote})
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete old remote person with an active like" do
      person = create_remote_person()
      insert_like(person.uri)
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete old remote person with only an unliked like" do
      person = create_remote_person()
      insert_like(person.uri, unliked_at: DateTime.utc_now(:second))
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "deletes an old remote person whose only likes are on remote entries, with those likes" do
      person = create_remote_person()
      entry = insert_entry(create_remote_person().uri)
      like = insert_like_on(person.uri, entry.uri)
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      refute Repo.get(Person, person.id)
      refute Repo.get(Like, like.id)
    end

    test "does not delete an old remote person who liked a local entry" do
      person = create_remote_person()
      insert_like_on(person.uri, Revix.EntriesFixtures.checkin_fixture().uri)
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "keeps the likes of remote people it doesn't purge" do
      kept = create_remote_person()
      entry = insert_entry(create_remote_person().uri)
      on_remote = insert_like_on(kept.uri, entry.uri)
      insert_like(kept.uri)
      backdate_person(kept, 25)

      recent = create_remote_person()
      recent_like = insert_like_on(recent.uri, entry.uri)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, kept.id)
      assert Repo.get(Like, on_remote.id)
      assert Repo.get(Like, recent_like.id)
    end

    test "does not delete old remote person tagged as companion" do
      person = create_remote_person()
      insert_entry_person(person.uri)
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete old remote person who sent a ping" do
      person = create_remote_person()
      insert_ping(person.uri)
      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete old remote person who is a follow actor (as follower)" do
      person = create_remote_person()
      id = Revix.Ecto.Base58Id.autogenerate()

      Repo.insert!(%Follow{
        id: id,
        uri: "https://remote.example.com/follows/#{id}",
        follower_uri: person.uri,
        following_uri: "https://localhost:4000/people/localuser",
        origin: :remote,
        accepted_at: DateTime.utc_now(:second)
      })

      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete old remote person who is a follow actor (as followee)" do
      person = create_remote_person()
      id = Revix.Ecto.Base58Id.autogenerate()

      Repo.insert!(%Follow{
        id: id,
        uri: "tag:revix,#{Date.utc_today()}:follow:#{id}",
        follower_uri: "https://localhost:4000/people/localuser",
        following_uri: person.uri,
        origin: :local
      })

      backdate_person(person, 25)

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete remote person within grace period with no activity" do
      person = create_remote_person()

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "does not delete local person with no activity past threshold" do
      person = unconfirmed_person_fixture()

      past = DateTime.add(DateTime.utc_now(), -25 * 3_600, :second)
      Repo.update_all(from(p in Person, where: p.id == ^person.id), set: [inserted_at: past])

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, person.id)
    end

    test "purges only inactive old remote people among mixed set" do
      active = create_remote_person()
      insert_entry(active.uri)
      backdate_person(active, 25)

      inactive_old = create_remote_person()
      backdate_person(inactive_old, 25)

      inactive_recent = create_remote_person()

      assert :ok = perform_job(PurgeInactiveRemotePeopleWorker, %{})

      assert Repo.get(Person, active.id)
      refute Repo.get(Person, inactive_old.id)
      assert Repo.get(Person, inactive_recent.id)
    end

    test "runs the same queries however many people it checks" do
      queries_for = fn count ->
        for _ <- 1..count, do: create_remote_person() |> backdate_person(25)
        count_queries(fn -> perform_job(PurgeInactiveRemotePeopleWorker, %{}) end)
      end

      assert queries_for.(1) == queries_for.(5)
    end
  end

  defp count_queries(fun) do
    test_pid = self()
    handler = "count-queries-#{inspect(test_pid)}"

    :telemetry.attach(
      handler,
      [:revix, :repo, :query],
      fn _, _, _, _ ->
        if self() == test_pid, do: send(test_pid, :query)
      end,
      nil
    )

    fun.()
    :telemetry.detach(handler)
    count_messages(:query, 0)
  end

  defp count_messages(message, count) do
    receive do
      ^message -> count_messages(message, count + 1)
    after
      0 -> count
    end
  end
end
