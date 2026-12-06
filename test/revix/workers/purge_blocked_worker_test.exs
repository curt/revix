defmodule Revix.Workers.PurgeBlockedWorkerTest do
  use Revix.DataCase, async: false

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures

  alias Revix.Blocks
  alias Revix.Entries.Entry
  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.People.Person
  alias Revix.Workers.PurgeBlockedWorker

  defp remote_person(uri) do
    {:ok, person} =
      Revix.Federation.Actors.upsert_remote_person(%{
        uri: uri,
        public_key: "fake-key",
        username: "x",
        display_name: "X"
      })

    person
  end

  defp remote_note(author_uri) do
    {:ok, entry} =
      Revix.Entries.Inbound.create_inbound_note(%{
        uri: "#{author_uri}/notes/1",
        url: "#{author_uri}/notes/1",
        author_uri: author_uri,
        content_html: "<p>Hi</p>",
        published_at_utc: ~U[2026-05-14 10:00:00Z]
      })

    entry
  end

  defp remote_like(author_uri) do
    {:ok, like} =
      Revix.Likes.upsert_inbound_like(%{
        author_uri: author_uri,
        object_uri: "https://example.com/entries/abc",
        like_uri: "#{author_uri}/likes/1"
      })

    like
  end

  defp remote_follow(follower_uri, following_uri) do
    {:ok, follow} =
      Revix.Follows.upsert_inbound_follow(%{
        uri: "#{follower_uri}/follows/1",
        follower_uri: follower_uri,
        following_uri: following_uri
      })

    follow
  end

  defp purge(block), do: perform_job(PurgeBlockedWorker, %{"block_id" => block.id})

  test "purges every remote actor on a blocked domain, wherever they appear" do
    {:ok, block} = Blocks.create_block(%{"kind" => "domain", "value" => "blocked.test"})
    local = person_fixture()

    # Each actor is known only from one kind of row.
    person = remote_person("https://blocked.test/users/person")
    note = remote_note("https://a.blocked.test/users/author")
    like = remote_like("https://blocked.test/users/liker")
    follow = remote_follow("https://blocked.test/users/follower", local.uri)

    assert :ok = purge(block)

    refute Repo.get(Person, person.id)
    refute Repo.get(Entry, note.id)
    refute Repo.get(Like, like.id)
    refute Repo.get(Follow, follow.id)
  end

  test "purges only the exact actor of a user block" do
    {:ok, block} =
      Blocks.create_block(%{"kind" => "user", "value" => "https://blocked.test/users/eve"})

    blocked = remote_note("https://blocked.test/users/eve")
    neighbour = remote_note("https://blocked.test/users/bob")

    assert :ok = purge(block)

    refute Repo.get(Entry, blocked.id)
    assert Repo.get(Entry, neighbour.id)
  end

  test "leaves unblocked remote actors and local data alone" do
    {:ok, block} = Blocks.create_block(%{"kind" => "domain", "value" => "blocked.test"})
    local = person_fixture()
    checkin = checkin_fixture()
    other = remote_note("https://notblocked.test/users/a")
    other_person = remote_person("https://notblocked.test/users/b")

    assert :ok = purge(block)

    assert Repo.get(Person, local.id)
    assert Repo.get(Entry, checkin.id)
    assert Repo.get(Entry, other.id)
    assert Repo.get(Person, other_person.id)
  end

  test "records when the block was purged" do
    {:ok, block} = Blocks.create_block(%{"kind" => "domain", "value" => "blocked.test"})

    assert :ok = purge(block)
    assert %DateTime{} = Blocks.get_block(block.id).purged_at
  end

  test "does nothing when the block was removed before the job ran" do
    {:ok, block} = Blocks.create_block(%{"kind" => "domain", "value" => "blocked.test"})
    note = remote_note("https://blocked.test/users/eve")
    {:ok, _} = Blocks.delete_block(block)

    assert :ok = purge(block)
    assert Repo.get(Entry, note.id)
  end
end
