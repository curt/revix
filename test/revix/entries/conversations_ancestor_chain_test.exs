defmodule Revix.Entries.ConversationsAncestorChainTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.Entries.Conversations

  alias Revix.Entries.Notes

  setup do
    scope = person_scope_fixture()
    checkin = checkin_fixture(%{place_uri: place_fixture().uri})
    %{scope: scope, checkin: checkin}
  end

  defp remote_note(slug, in_reply_to) do
    {:ok, note} =
      Revix.Entries.Inbound.create_inbound_note(%{
        uri: "https://remote.example.com/notes/#{slug}",
        url: "https://remote.example.com/notes/#{slug}",
        author_uri: "https://remote.example.com/users/alice",
        content_html: slug,
        in_reply_to_uri: in_reply_to,
        context: nil,
        published_at_utc: ~U[2024-01-01 10:00:00Z]
      })

    note
  end

  defp reply_chain(root_uri, length) do
    Enum.reduce(1..length, {root_uri, nil}, fn n, {parent_uri, _} ->
      note = remote_note("chain-#{System.unique_integer([:positive])}-#{n}", parent_uri)
      {note.uri, note}
    end)
    |> elem(1)
  end

  test "a reply to a checkin has the checkin as root and no notes between", %{
    scope: scope,
    checkin: checkin
  } do
    note = comment_fixture(scope, checkin)

    assert {:ok, root, []} = Conversations.ancestor_chain(note)
    assert root.id == checkin.id
  end

  test "lists the notes between root and note, oldest first", %{scope: scope, checkin: checkin} do
    first = comment_fixture(scope, checkin)
    second = reply_fixture(scope, first)
    third = reply_fixture(scope, second)

    assert {:ok, root, ancestors} = Conversations.ancestor_chain(third)
    assert root.id == checkin.id
    assert Enum.map(ancestors, & &1.id) == [first.id, second.id]
  end

  test "preloads what the conversation header and rows display", %{
    scope: scope,
    checkin: checkin
  } do
    first = comment_fixture(scope, checkin)
    second = reply_fixture(scope, first)

    assert {:ok, root, [ancestor]} = Conversations.ancestor_chain(second)
    assert root.place.uri == checkin.place_uri
    assert root.author.uri == checkin.author_uri
    assert ancestor.author.uri == scope.person.uri
    assert ancestor.entry_images == []
  end

  test "finds a post as the root", %{scope: scope} do
    post = post_fixture()
    note = comment_fixture(scope, post)

    assert {:ok, root, []} = Conversations.ancestor_chain(note)
    assert root.id == post.id
  end

  test "a remote note that replies to nothing is its own root" do
    note = remote_note("loose", nil)

    assert {:ok, root, []} = Conversations.ancestor_chain(note)
    assert root.id == note.id
    refute match?(%Ecto.Association.NotLoaded{}, root.author)
  end

  test "a remote note whose parent is unknown is its own root" do
    note = remote_note("lost", "https://remote.example.com/notes/never-fetched")

    assert {:ok, root, []} = Conversations.ancestor_chain(note)
    assert root.id == note.id
  end

  test "the topmost stored remote note is the root when the chain breaks above it" do
    top = remote_note("top", "https://remote.example.com/notes/never-fetched")
    middle = remote_note("middle", top.uri)
    note = remote_note("bottom", middle.uri)

    assert {:ok, root, [between]} = Conversations.ancestor_chain(note)
    assert root.id == top.id
    assert between.id == middle.id
  end

  describe "get_note_page_entry/1" do
    test "finds a remote checkin and a note, but not a local checkin", %{checkin: checkin} do
      note = remote_note("page", nil)
      assert {:ok, %{id: id}} = Notes.get_note_page_entry(note.id)
      assert id == note.id
      assert {:error, :not_found} = Notes.get_note_page_entry(checkin.id)
    end

    test "is not found for a malformed id" do
      assert {:error, :not_found} = Notes.get_note_page_entry("not-an-id")
    end
  end

  test "a checkin is its own root", %{checkin: checkin} do
    assert {:ok, root, []} = Conversations.ancestor_chain(checkin)
    assert root.id == checkin.id
    refute match?(%Ecto.Association.NotLoaded{}, root.place)
  end

  test "is not found for a local note that replies to nothing", %{checkin: checkin, scope: scope} do
    note = comment_fixture(scope, checkin)
    {:ok, note} = note |> Ecto.Changeset.change(in_reply_to_uri: nil) |> Revix.Repo.update()

    assert {:error, :not_found} = Conversations.ancestor_chain(note)
  end

  test "is not found when a local note tops a broken chain", %{checkin: checkin, scope: scope} do
    top = comment_fixture(scope, checkin)
    note = remote_note("under-local", top.uri)

    {:ok, _} =
      top
      |> Ecto.Changeset.change(in_reply_to_uri: "https://example.com/gone")
      |> Revix.Repo.update()

    assert {:error, :not_found} = Conversations.ancestor_chain(note)
  end

  test "is not found for a note that replies to itself" do
    note = remote_note("loop", "https://remote.example.com/notes/loop")

    assert {:error, :not_found} = Conversations.ancestor_chain(note)
  end

  test "is not found for two notes that reply to each other" do
    a = remote_note("a", "https://remote.example.com/notes/b")
    remote_note("b", "https://remote.example.com/notes/a")

    assert {:error, :not_found} = Conversations.ancestor_chain(a)
  end

  test "follows a chain of 50 replies to its checkin", %{checkin: checkin} do
    leaf = reply_chain(checkin.uri, 50)

    assert {:ok, root, ancestors} = Conversations.ancestor_chain(leaf)
    assert root.id == checkin.id
    assert length(ancestors) == 49
  end

  test "gives up on a chain longer than 50 replies", %{checkin: checkin} do
    leaf = reply_chain(checkin.uri, 51)

    assert {:error, :not_found} = Conversations.ancestor_chain(leaf)
  end

  test "takes a smaller limit", %{scope: scope, checkin: checkin} do
    first = comment_fixture(scope, checkin)
    second = reply_fixture(scope, first)

    assert {:error, :not_found} = Conversations.ancestor_chain(second, 1)
    assert {:ok, _root, [_]} = Conversations.ancestor_chain(second, 2)
  end
end
