defmodule Revix.Entries.EngagementTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.LikesFixtures
  import Revix.PeopleFixtures
  import Revix.QueryCounter

  alias Revix.Entries
  alias Revix.Entries.Conversation
  alias Revix.Entries.Conversations
  alias Revix.Entries.Engagement

  setup do
    %{scope: person_scope_fixture()}
  end

  defp for_entry(entry, viewer \\ "https://example.com/people/viewer"),
    do: [entry] |> Engagement.for_entries(viewer) |> Map.fetch!(entry.uri)

  # What the conversation view lists, which the batched count must match.
  defp listed(%{uri: uri} = entry) do
    {:ok, root, _ancestors} = Conversations.ancestor_chain(entry)
    notes = Conversations.get_conversation(root)

    rows =
      if root.uri == uri,
        do: Conversation.flatten(uri, notes),
        else: Conversation.subtree(uri, notes)

    Enum.count(rows, &is_nil(&1.note.tombstoned_at))
  end

  defp assert_replies(entry, expected) do
    assert {for_entry(entry).reply_count, listed(entry)} == {expected, expected}
  end

  describe "likes" do
    test "are counted, and yours marked, per entry", %{scope: scope} do
      [mine, theirs, quiet] = for _ <- 1..3, do: post_fixture()
      like_fixture(%{author_uri: scope.person.uri, object_uri: mine.uri})
      like_fixture(%{object_uri: mine.uri})
      like_fixture(%{object_uri: theirs.uri})

      engagement = Engagement.for_entries([mine, theirs, quiet], scope.person.uri)

      assert engagement == %{
               mine.uri => %{like_count: 2, liked: true, reply_count: 0},
               theirs.uri => %{like_count: 1, liked: false, reply_count: 0},
               quiet.uri => %{like_count: 0, liked: false, reply_count: 0}
             }
    end
  end

  describe "replies" do
    test "are counted at any depth, per entry", %{scope: scope} do
      [busy, other] = [post_fixture(), checkin_fixture()]
      first = comment_fixture(scope, busy)
      second = reply_fixture(scope, first)
      reply_fixture(scope, second)
      comment_fixture(scope, busy)
      comment_fixture(scope, other)

      assert_replies(busy, 4)
      assert_replies(other, 1)
      assert_replies(first, 2)
      assert_replies(second, 1)
    end

    test "leave out deleted ones but not the replies below them", %{scope: scope} do
      post = post_fixture()
      gone = comment_fixture(scope, post)
      reply_fixture(scope, gone)
      {:ok, _} = Entries.tombstone_entry(gone)

      assert_replies(post, 1)
    end

    test "include ones filed in the thread whose parent was never fetched" do
      orphan = "https://elsewhere.example/missing"

      for entry <- [post_fixture(), checkin_fixture()] do
        remote_note_fixture(%{in_reply_to_uri: orphan, context: entry.context})
        remote_note_fixture(%{in_reply_to_uri: orphan, context: entry.uri})

        assert_replies(entry, 2)
      end
    end

    test "of a local note whose parent is gone leave out the rest of its thread", ctx do
      post = post_fixture()
      [stray, _other] = for _ <- 1..2, do: comment_fixture(ctx.scope, post)
      reply_fixture(ctx.scope, stray)
      Repo.delete!(post)

      assert for_entry(stray).reply_count == 1
    end

    test "include ones sent with no thread" do
      top = remote_note_fixture()
      reply = remote_note_fixture(%{in_reply_to_uri: top.uri})
      remote_note_fixture(%{in_reply_to_uri: reply.uri})

      assert_replies(top, 2)
    end

    test "of a top-level note include its whole thread; of a reply, only those below it" do
      thread = "https://remote.example/threads/1"
      top = remote_note_fixture(%{context: thread})
      reply = remote_note_fixture(%{context: thread, in_reply_to_uri: top.uri})
      remote_note_fixture(%{context: thread, in_reply_to_uri: reply.uri})
      remote_note_fixture(%{context: thread, in_reply_to_uri: top.uri})

      assert_replies(top, 3)
      assert_replies(reply, 1)
    end

    test "of a remote note whose parent was never fetched count as a top-level note's do" do
      thread = "https://elsewhere.example/threads/1"
      missing = "https://elsewhere.example/missing"
      note = remote_note_fixture(%{context: thread, in_reply_to_uri: missing})
      remote_note_fixture(%{context: thread, in_reply_to_uri: missing})

      assert_replies(note, 1)
    end

    test "count once a note that is in the thread twice over", %{scope: scope} do
      post = post_fixture()
      comment = comment_fixture(scope, post)
      remote_note_fixture(%{in_reply_to_uri: comment.uri, context: post.uri})

      assert_replies(post, 2)
    end

    test "end at a reply cycle" do
      post = post_fixture()
      [x, y] = for n <- ["x", "y"], do: "https://remote.example/notes/cycle-#{n}-#{post.id}"
      remote_note_fixture(%{uri: x, in_reply_to_uri: y, context: post.context})
      remote_note_fixture(%{uri: y, in_reply_to_uri: x})

      assert_replies(post, 2)
      assert Repo.get_by!(Entries.Entry, uri: x) |> for_entry() |> Map.get(:reply_count) == 1
    end

    test "are only notes", %{scope: scope} do
      post = post_fixture()
      comment = comment_fixture(scope, post)
      post_fixture(%{context: post.context, in_reply_to_uri: post.uri})
      post_fixture(%{in_reply_to_uri: comment.uri})

      assert_replies(post, 1)
    end
  end

  test "takes as many queries for five entries as for one", %{scope: scope} do
    posts =
      for _ <- 1..5 do
        post = post_fixture()
        comment_fixture(scope, post)
        like_fixture(%{object_uri: post.uri})
        post
      end

    count = fn entries ->
      count_queries(fn -> Engagement.for_entries(entries, scope.person.uri) end)
    end

    assert count.(Enum.take(posts, 1)) == 3
    assert count.(posts) == 3
    assert count.([]) == 0
    assert Engagement.for_entries([], scope.person.uri) == %{}
  end
end
