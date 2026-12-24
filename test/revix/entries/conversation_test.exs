defmodule Revix.Entries.ConversationTest do
  use ExUnit.Case, async: true

  alias Revix.Entries.Conversation
  alias Revix.Entries.Entry

  @root "https://revix.example/checkins/root"

  defp note(id, parent, minute, attrs \\ %{}) do
    struct!(
      Entry,
      Map.merge(
        %{
          id: id,
          uri: "https://revix.example/notes/#{id}",
          type: :note,
          in_reply_to_uri: parent,
          published_at_utc: DateTime.add(~U[2026-12-01 12:00:00Z], minute, :minute)
        },
        attrs
      )
    )
  end

  defp uri(id), do: "https://revix.example/notes/#{id}"
  defp ids(rows), do: Enum.map(rows, & &1.note.id)

  describe "flatten/2" do
    test "returns no rows for a conversation with no notes" do
      assert Conversation.flatten(@root, []) == []
    end

    test "orders replies depth-first, each sibling group oldest first" do
      notes = [
        note("a", @root, 1),
        note("b", @root, 2),
        note("a1", uri("a"), 3),
        note("b1", uri("b"), 4),
        note("a2", uri("a"), 5),
        note("a1x", uri("a1"), 6)
      ]

      assert ids(Conversation.flatten(@root, notes)) == ["a", "a1", "a1x", "a2", "b", "b1"]
    end

    test "sorts by published time whatever order the notes arrive in" do
      notes = [note("late", @root, 9), note("early", @root, 1), note("mid", @root, 5)]

      assert ids(Conversation.flatten(@root, notes)) == ["early", "mid", "late"]
    end

    test "puts notes with no published time after their dated siblings" do
      notes = [note("undated", @root, 0, %{published_at_utc: nil}), note("dated", @root, 3)]

      assert ids(Conversation.flatten(@root, notes)) == ["dated", "undated"]
    end

    test "marks a row whose parent is the row directly above" do
      notes = [note("a", @root, 1), note("a1", uri("a"), 2), note("b", @root, 3)]

      assert [
               %{note: %{id: "a"}, follows_parent?: false, connects_next?: true},
               %{note: %{id: "a1"}, follows_parent?: true, connects_next?: false},
               %{note: %{id: "b"}, follows_parent?: false, connects_next?: false}
             ] = Conversation.flatten(@root, notes)
    end

    test "does not mark a reply whose parent is further up" do
      notes = [
        note("a", @root, 1),
        note("a1", uri("a"), 2),
        note("a2", uri("a"), 3)
      ]

      assert [_, _, %{note: %{id: "a2"}, follows_parent?: false}] =
               Conversation.flatten(@root, notes)
    end

    test "keeps a tombstoned note in place so its replies stay under it" do
      notes = [
        note("gone", @root, 1, %{tombstoned_at: ~U[2026-12-02 00:00:00Z]}),
        note("kid", uri("gone"), 2),
        note("b", @root, 3)
      ]

      assert ids(Conversation.flatten(@root, notes)) == ["gone", "kid", "b"]
    end

    test "appends notes whose parent is missing, oldest first, with their replies" do
      notes = [
        note("a", @root, 1),
        note("orphan2", uri("missing"), 4),
        note("orphan1", uri("missing"), 2),
        note("orphan1-kid", uri("orphan1"), 5)
      ]

      assert ids(Conversation.flatten(@root, notes)) == [
               "a",
               "orphan1",
               "orphan1-kid",
               "orphan2"
             ]
    end

    test "includes notes caught in a reply cycle without looping" do
      notes = [
        note("a", @root, 1),
        note("x", uri("y"), 2),
        note("y", uri("x"), 3)
      ]

      assert ids(Conversation.flatten(@root, notes)) == ["a", "x", "y"]
    end

    test "never repeats a note that replies to itself" do
      notes = [note("self", uri("self"), 1)]

      assert ids(Conversation.flatten(@root, notes)) == ["self"]
    end
  end

  describe "subtree/2" do
    test "returns only the descendants of the focused note, depth-first" do
      notes = [
        note("a", @root, 1),
        note("a1", uri("a"), 2),
        note("b", @root, 3),
        note("a1x", uri("a1"), 4),
        note("a2", uri("a"), 5),
        note("orphan", uri("missing"), 6)
      ]

      assert ids(Conversation.subtree(uri("a"), notes)) == ["a1", "a1x", "a2"]
    end

    test "leaves out the focused note itself when it sits in a reply cycle" do
      notes = [note("x", uri("y"), 1), note("y", uri("x"), 2)]

      assert ids(Conversation.subtree(uri("x"), notes)) == ["y"]
    end

    test "returns no rows for a note that replies only to itself" do
      assert Conversation.subtree(uri("self"), [note("self", uri("self"), 1)]) == []
    end

    test "returns no rows for a note with no replies" do
      assert Conversation.subtree(uri("a"), [note("a", @root, 1)]) == []
    end

    test "marks rows the same way as flatten/2" do
      notes = [note("a", @root, 1), note("a1", uri("a"), 2), note("a1x", uri("a1"), 3)]

      assert [
               %{note: %{id: "a1"}, follows_parent?: false, connects_next?: true},
               %{note: %{id: "a1x"}, follows_parent?: true, connects_next?: false}
             ] = Conversation.subtree(uri("a"), notes)
    end
  end

  describe "depth" do
    defp depths(rows), do: Enum.map(rows, &{&1.note.id, &1.depth})

    test "counts the replies between a row and the root" do
      notes = [
        note("a", @root, 1),
        note("a1", uri("a"), 2),
        note("a1x", uri("a1"), 3),
        note("a2", uri("a"), 4),
        note("b", @root, 5)
      ]

      assert depths(Conversation.flatten(@root, notes)) ==
               [{"a", 0}, {"a1", 1}, {"a1x", 2}, {"a2", 1}, {"b", 0}]
    end

    test "starts over at a note whose parent is missing, and at each note in a cycle" do
      notes = [
        note("a", @root, 1),
        note("a1", uri("a"), 2),
        note("orphan", uri("missing"), 3),
        note("orphan-kid", uri("orphan"), 4),
        note("x", uri("y"), 5),
        note("y", uri("x"), 6)
      ]

      assert depths(Conversation.flatten(@root, notes)) ==
               [{"a", 0}, {"a1", 1}, {"orphan", 0}, {"orphan-kid", 1}, {"x", 0}, {"y", 0}]
    end

    test "is relative to the focused note in a subtree" do
      notes = [note("a", @root, 1), note("a1", uri("a"), 2), note("a1x", uri("a1"), 3)]

      assert depths(Conversation.subtree(uri("a"), notes)) == [{"a1", 0}, {"a1x", 1}]
    end
  end

  describe "reply_counts/1" do
    test "counts direct replies to each entry or note" do
      notes = [
        note("a", @root, 1),
        note("b", @root, 2),
        note("a1", uri("a"), 3)
      ]

      assert Conversation.reply_counts(notes) == %{@root => 2, uri("a") => 1}
    end

    test "leaves tombstoned replies out of the counts" do
      notes = [
        note("a", @root, 1),
        note("gone", @root, 2, %{tombstoned_at: ~U[2026-12-02 00:00:00Z]})
      ]

      assert Conversation.reply_counts(notes) == %{@root => 1}
    end
  end
end
