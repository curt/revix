defmodule Revix.Entries.Conversation do
  @moduledoc """
  Orders the notes in a conversation for display as a flat list.

  Replies are listed depth-first: each note is followed by its replies (and
  theirs) before its next sibling, and siblings run oldest first. Every row says
  whether its parent is the row directly above (`follows_parent?`) and whether
  the row below replies to it (`connects_next?`), so a template can draw a
  thread line between the two or name the parent instead. `depth` counts the
  replies between a row and the entry or note the list is about: 0 for a
  direct reply, or for one whose parent the list doesn't lead to.

  Pure functions over a list of `%Entry{}` notes; nothing here reads the
  database.
  """

  @doc """
  Every note in the conversation rooted at `root_uri`, depth-first. Notes whose
  parent isn't in the list (not fetched, or hard-deleted) follow at the end,
  oldest first, each with its own replies; notes caught in a reply cycle come
  last of all.
  """
  def flatten(root_uri, notes) do
    notes = chronological(notes)
    children = Enum.group_by(notes, & &1.in_reply_to_uri)
    known = MapSet.new(notes, & &1.uri)

    {ordered, visited} = walk(Map.get(children, root_uri, []), 0, children, MapSet.new(), [])

    orphans = Enum.reject(notes, &(&1.in_reply_to_uri in known))
    {ordered, visited} = walk(orphans, 0, children, visited, ordered)

    stragglers = for note <- notes, note.uri not in visited, do: {note, 0}

    to_rows(Enum.reverse(ordered) ++ stragglers)
  end

  @doc "The replies under `focus_uri`, at any depth, in the same order and shape as `flatten/2`."
  def subtree(focus_uri, notes) do
    notes = chronological(notes)
    children = Enum.group_by(notes, & &1.in_reply_to_uri)

    {ordered, _visited} =
      walk(Map.get(children, focus_uri, []), 0, children, MapSet.new([focus_uri]), [])

    to_rows(Enum.reverse(ordered))
  end

  @doc "A map from each entry or note URI to its number of direct, non-deleted replies."
  def reply_counts(notes) do
    notes
    |> Enum.filter(&is_nil(&1.tombstoned_at))
    |> Enum.frequencies_by(& &1.in_reply_to_uri)
  end

  # Undated notes sort after dated ones; the sort is stable, so ties keep
  # their incoming order.
  defp chronological(notes), do: Enum.sort_by(notes, &published_key/1)

  defp published_key(%{published_at_utc: nil}), do: {1, 0}

  defp published_key(%{published_at_utc: published}),
    do: {0, DateTime.to_unix(published, :microsecond)}

  # Collects `{note, depth}` pairs, last first.
  defp walk([], _depth, _children, visited, acc), do: {acc, visited}

  defp walk([note | rest], depth, children, visited, acc) do
    {acc, visited} =
      visit(note, MapSet.member?(visited, note.uri), depth, children, visited, acc)

    walk(rest, depth, children, visited, acc)
  end

  defp visit(_note, true, _depth, _children, visited, acc), do: {acc, visited}

  defp visit(note, false, depth, children, visited, acc) do
    children_of = Map.get(children, note.uri, [])
    walk(children_of, depth + 1, children, MapSet.put(visited, note.uri), [{note, depth} | acc])
  end

  defp to_rows(placed) do
    notes = Enum.map(placed, &elem(&1, 0))
    previous = [nil | notes]
    following = Enum.drop(notes, 1) ++ [nil]

    [placed, previous, following]
    |> Enum.zip_with(fn [{note, depth}, above, below] ->
      %{
        note: note,
        depth: depth,
        follows_parent?: replies_to?(note, above),
        connects_next?: replies_to?(below, note)
      }
    end)
  end

  defp replies_to?(%{in_reply_to_uri: uri}, %{uri: uri}), do: true
  defp replies_to?(_note, _other), do: false
end
