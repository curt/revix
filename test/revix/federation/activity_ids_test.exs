defmodule Revix.Federation.ActivityIdsTest do
  use ExUnit.Case, async: true

  alias Ecto.Changeset
  alias Revix.Federation.ActivityIds
  alias Revix.Follows.Follow

  @day 24 * 60 * 60

  defp record(fields), do: struct!(%Follow{uri: "current"}, fields)
  defp ago(seconds), do: DateTime.add(DateTime.utc_now(:second), -seconds)
  defp ids(prefix, range), do: Enum.map(range, &"#{prefix}#{&1}")

  describe "undone?/2" do
    test "knows only the ids undone" do
      record = record(undone_uris: ["a"], earlier_uris: ["b"])

      assert ActivityIds.undone?(record, "a")
      refute ActivityIds.undone?(record, "b")
      refute ActivityIds.undone?(record, "current")
    end
  end

  describe "replace/3" do
    test "keeps the replaced id and notes when" do
      changeset = ActivityIds.replace(record(earlier_uris: ["a"]), :uri, "new")

      assert %{uri: "new", earlier_uris: ["current", "a"], uri_replaced_at: at} =
               changeset.changes

      assert DateTime.diff(DateTime.utc_now(), at) in 0..5
    end

    test "changes nothing for the current id" do
      assert ActivityIds.replace(record([]), :uri, "current").changes == %{}
    end

    test "an earlier id sent again is current, not earlier" do
      changeset = ActivityIds.replace(record(earlier_uris: ["b", "a"]), :uri, "a")
      assert %{uri: "a", earlier_uris: ["current", "b"]} = changeset.changes
    end

    test "keeps the 20 newest" do
      changeset = ActivityIds.replace(record(earlier_uris: ids("e", 1..20)), :uri, "new")
      assert changeset.changes.earlier_uris == ["current" | ids("e", 1..19)]
    end
  end

  describe "undo/3" do
    test "ends a record that never had another id" do
      assert ActivityIds.undo(record([]), :uri, "current") == :ended
    end

    test "goes back to the id replaced less than a day ago" do
      replaced_at = ago(@day - 60)

      record =
        record(earlier_uris: ["b", "a"], uri_replaced_at: replaced_at, undone_uris: ["z"])

      assert {:kept, changeset} = ActivityIds.undo(record, :uri, "current")

      # The time stays, so the next Undo can go back further.
      assert %Follow{
               uri: "b",
               earlier_uris: ["a"],
               undone_uris: ["current", "z"],
               uri_replaced_at: ^replaced_at
             } = Changeset.apply_changes(changeset)
    end

    test "ends a record whose id was replaced a day ago" do
      record = record(earlier_uris: ["a"], uri_replaced_at: ago(@day))
      assert ActivityIds.undo(record, :uri, "current") == :ended
    end

    test "forgets an earlier id" do
      record = record(earlier_uris: ["b", "a"], uri_replaced_at: ago(0))

      assert {:kept, changeset} = ActivityIds.undo(record, :uri, "a")
      assert changeset.changes == %{earlier_uris: ["b"], undone_uris: ["a"]}
    end

    test "remembers an unknown id, the 20 newest once each" do
      record = record(undone_uris: ids("u", 1..20))

      assert {:kept, changeset} = ActivityIds.undo(record, :uri, "new")
      assert changeset.changes == %{undone_uris: ["new" | ids("u", 1..19)]}

      assert {:kept, changeset} = ActivityIds.undo(record, :uri, "u3")
      assert changeset.changes == %{undone_uris: ["u3", "u1", "u2" | ids("u", 4..20)]}
    end
  end

  describe "undo/4 with an id never seen" do
    test "ends a record whose id has stood for a day" do
      assert ActivityIds.undo(record([]), :uri, "new", ago(@day)) == :ended

      replaced = record(earlier_uris: ["a"], uri_replaced_at: ago(@day))
      assert ActivityIds.undo(replaced, :uri, "new", ago(9 * @day)) == :ended
    end

    test "only remembers it within a day of the start or the last id" do
      replaced = record(earlier_uris: ["a"], uri_replaced_at: ago(@day - 60))

      for {record, since} <- [{record([]), ago(@day - 60)}, {replaced, ago(9 * @day)}] do
        assert {:kept, changeset} = ActivityIds.undo(record, :uri, "new", since)
        assert changeset.changes.undone_uris == ["new"]
      end
    end

    test "only remembers it for a record with no start, as one already ended" do
      replaced = record(earlier_uris: ["a"], uri_replaced_at: ago(9 * @day))
      assert {:kept, _} = ActivityIds.undo(replaced, :uri, "new", nil)
    end

    test "keeps the record for an id seen before, however late" do
      record =
        record(earlier_uris: ["a"], undone_uris: ["u"], uri_replaced_at: ago(9 * @day))

      for id <- ["a", "u"] do
        assert {:kept, _} = ActivityIds.undo(record, :uri, id, ago(9 * @day))
      end
    end
  end

  test "reset/1 drops earlier ids but not undone ones" do
    record = record(earlier_uris: ["a"], uri_replaced_at: ago(0), undone_uris: ["z"])

    assert ActivityIds.reset(record).changes == %{earlier_uris: [], uri_replaced_at: nil}
  end
end
