defmodule Revix.Entries.QueryTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.TagsFixtures

  alias Revix.Entries.{Entry, Query}
  alias Revix.Follows.Follow

  @followed "https://remote.example/users/alice"

  describe "ordered_tags_query/0" do
    test "sorts by name ignoring case, then by id" do
      tag_fixture(%{id: "TagC1111111", name: "canal"})
      tag_fixture(%{id: "TagB2222222", name: "Bridge"})
      tag_fixture(%{id: "TagB1111111", name: "bridge"})
      tag_fixture(%{id: "TagA1111111", name: "alley"})

      assert Enum.map(Repo.all(Query.ordered_tags_query()), & &1.id) ==
               ~w(TagA1111111 TagB1111111 TagB2222222 TagC1111111)
    end
  end

  describe "followed_remote_notes/2" do
    test "returns only live remote notes by followed authors" do
      viewer = person_fixture()

      Repo.insert!(%Follow{
        uri: "https://example.com/follows/1",
        follower_uri: viewer.uri,
        following_uri: @followed,
        origin: :local,
        accepted_at: ~U[2026-12-01 00:00:00Z]
      })

      note = remote_note()
      remote_note(%{type: :post})
      remote_note(%{origin: :local})
      remote_note(%{tombstoned_at: ~U[2026-12-02 00:00:00Z]})
      remote_note(%{author_uri: "https://remote.example/users/bob"})

      assert Enum.map(Repo.all(Query.followed_remote_notes(Entry, viewer.uri)), & &1.id) ==
               [note.id]
    end
  end

  defp remote_note(attrs \\ %{}) do
    post_fixture(Map.merge(%{type: :note, origin: :remote, author_uri: @followed}, attrs))
  end
end
