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

  test "reports a deleted draft at the top, whoever replied to it", %{scope: scope} do
    draft = deleted_draft_fixture()
    comment = draft_comment_fixture(scope, draft)

    for note <- [comment, remote_note("direct", draft.uri), remote_note("below", comment.uri)] do
      assert {:error, :draft_deleted} = Conversations.ancestor_chain(note)
      assert Conversations.under_draft?(note)
      assert :ok = Conversations.broadcast_to_conversation(note, :event)
    end
  end

  describe "below an erased comment" do
    test "finds the root by the thread, whatever its visibility", %{scope: scope} do
      for attrs <- [
            %{},
            %{visibility: :private},
            %{published_at_utc: nil, published_at_local: nil, published_tz: nil}
          ] do
        post = post_fixture(attrs)
        note = draft_comment_fixture(scope, erased_comment_fixture(scope, post))
        below = draft_comment_fixture(scope, note)

        assert {:ok, root, []} = Conversations.ancestor_chain(note)
        assert root.id == post.id
        refute match?(%Ecto.Association.NotLoaded{}, root.author)

        assert {:ok, ^root, [between]} = Conversations.ancestor_chain(below)
        assert between.id == note.id
        assert between.entry_images == []
      end
    end

    test "finds a root whose thread is its own URI, as before May 2026", %{scope: scope} do
      post = post_fixture()
      erased = erased_comment_fixture(scope, %{post | context: post.uri})

      assert {:ok, root, []} =
               scope |> draft_comment_fixture(erased) |> Conversations.ancestor_chain()

      assert root.id == post.id
    end

    test "goes by the topmost local note, not what another server claims", %{scope: scope} do
      post = post_fixture()
      erased = erased_comment_fixture(scope, post)
      silent = remote_note("silent", erased.uri)
      answer = draft_comment_fixture(scope, %{silent | context: post.context})

      assert {:ok, root, [between]} = Conversations.ancestor_chain(answer)
      assert {root.id, between.id} == {post.id, silent.id}

      comment = draft_comment_fixture(scope, deleted_draft_fixture())
      liar = "liar" |> remote_note(comment.uri) |> in_thread(post.context)
      assert {:error, :draft_deleted} = Conversations.ancestor_chain(liar)

      fooled = draft_comment_fixture(scope, liar)
      assert fooled.context == post.context
      assert {:error, :draft_deleted} = Conversations.ancestor_chain(fooled)
    end

    test "takes a remote note's word only for a thread kept here", %{scope: scope} do
      post = post_fixture()
      erased = erased_comment_fixture(scope, post)
      note = remote_note("told", erased.uri)

      assert {:ok, root, []} = note |> in_thread(post.context) |> Conversations.ancestor_chain()
      assert root.id == post.id

      for context <- [nil, "https://remote.example.com/contexts/1"] do
        assert {:error, :draft_deleted} =
                 note |> in_thread(context) |> Conversations.ancestor_chain()
      end
    end

    test "is no draft's when a local note's thread is another server's", %{scope: scope} do
      theirs = %{undated_remote_note_fixture() | context: "https://remote.example.com/contexts/1"}
      note = draft_comment_fixture(scope, erased_comment_fixture(scope, theirs))

      assert {:error, :not_found} = Conversations.ancestor_chain(note)
      refute Conversations.under_draft?(note)

      top = "top-theirs" |> remote_note(note.in_reply_to_uri)
      answer = draft_comment_fixture(scope, %{top | context: theirs.context})
      assert {:ok, root, []} = Conversations.ancestor_chain(answer)
      assert root.id == top.id
    end

    test "a remote or lesser entry in the same thread isn't the root", %{scope: scope} do
      draft = deleted_draft_fixture()
      comment = draft_comment_fixture(scope, draft)
      checkin_fixture(%{origin: :remote, context: draft.context})
      draft_comment_fixture(scope, draft)

      assert {:error, :draft_deleted} = Conversations.ancestor_chain(comment)
    end

    test "thread_roots/1 files entries under the contexts asked for alone" do
      old = post_fixture() |> in_thread(nil)
      new = post_fixture()

      roots = Conversations.thread_roots([old.uri, new.context, "tag:nowhere"])

      assert Map.new(roots, fn {context, root} -> {context, root.id} end) ==
               %{old.uri => old.id, new.context => new.id}
    end

    test "is a deleted draft's when a local note names no thread, or one gone from here", %{
      scope: scope
    } do
      note = draft_comment_fixture(scope, erased_comment_fixture(scope, post_fixture()))

      for context <- [nil, Revix.URLs.absolute_url("/posts/gone")] do
        assert {:error, :draft_deleted} =
                 note |> in_thread(context) |> Conversations.ancestor_chain()
      end
    end

    defp in_thread(note, context),
      do: note |> Ecto.Changeset.change(context: context) |> Revix.Repo.update!()
  end

  test "a reply too deep to know its root is addressed to no one", %{
    checkin: checkin,
    scope: scope
  } do
    reply = deep_reply_fixture(scope, checkin, 50)
    assert Conversations.addressed_as_conversation(reply).visibility == :public

    deeper = comment_fixture(scope, reply)
    assert Conversations.ancestor_chain(deeper) == {:error, :too_deep}
    assert Conversations.addressed_as_conversation(deeper).visibility == :private
  end

  test "is too deep for a note that replies to itself" do
    note = remote_note("loop", "https://remote.example.com/notes/loop")

    assert {:error, :too_deep} = Conversations.ancestor_chain(note)
  end

  test "is too deep for two notes that reply to each other" do
    a = remote_note("a", "https://remote.example.com/notes/b")
    remote_note("b", "https://remote.example.com/notes/a")

    assert {:error, :too_deep} = Conversations.ancestor_chain(a)
  end

  test "follows a chain of 50 replies to its checkin", %{checkin: checkin} do
    leaf = reply_chain(checkin.uri, 50)

    assert {:ok, root, ancestors} = Conversations.ancestor_chain(leaf)
    assert root.id == checkin.id
    assert length(ancestors) == 49
  end

  test "gives up on a chain longer than 50 replies", %{checkin: checkin} do
    leaf = reply_chain(checkin.uri, 51)

    assert {:error, :too_deep} = Conversations.ancestor_chain(leaf)
  end

  test "takes a smaller limit", %{scope: scope, checkin: checkin} do
    first = comment_fixture(scope, checkin)
    second = reply_fixture(scope, first)

    assert {:error, :too_deep} = Conversations.ancestor_chain(second, 1)
    assert {:ok, _root, [_]} = Conversations.ancestor_chain(second, 2)
  end
end
