defmodule Revix.Entries.Conversation do
  @moduledoc """
  Orders the notes in a conversation for display as a flat list.

  Replies are listed depth-first: each note is followed by its replies (and
  theirs) before its next sibling, and siblings run oldest first. Every row says
  whether its parent is the row directly above (`follows_parent?`) and whether
  the row below replies to it (`connects_next?`), so a template can draw a
  thread line between the two or name the parent instead.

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

    {ordered, visited} = walk(Map.get(children, root_uri, []), children, MapSet.new(), [])

    orphans = Enum.reject(notes, &(&1.in_reply_to_uri in known))
    {ordered, visited} = walk(orphans, children, visited, ordered)

    stragglers = Enum.reject(notes, &MapSet.member?(visited, &1.uri))

    to_rows(Enum.reverse(ordered) ++ stragglers)
  end

  @doc "The replies under `focus_uri`, at any depth, in the same order and shape as `flatten/2`."
  def subtree(focus_uri, notes) do
    notes = chronological(notes)
    children = Enum.group_by(notes, & &1.in_reply_to_uri)

    {ordered, _visited} =
      walk(Map.get(children, focus_uri, []), children, MapSet.new([focus_uri]), [])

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

  defp walk([], _children, visited, acc), do: {acc, visited}

  defp walk([note | rest], children, visited, acc) do
    {acc, visited} = visit(note, MapSet.member?(visited, note.uri), children, visited, acc)
    walk(rest, children, visited, acc)
  end

  defp visit(_note, true, _children, visited, acc), do: {acc, visited}

  defp visit(note, false, children, visited, acc) do
    walk(Map.get(children, note.uri, []), children, MapSet.put(visited, note.uri), [note | acc])
  end

  defp to_rows(notes) do
    previous = [nil | notes]
    following = Enum.drop(notes, 1) ++ [nil]

    [notes, previous, following]
    |> Enum.zip_with(fn [note, above, below] ->
      %{
        note: note,
        follows_parent?: replies_to?(note, above),
        connects_next?: replies_to?(below, note)
      }
    end)
  end

  defp replies_to?(%{in_reply_to_uri: uri}, %{uri: uri}), do: true
  defp replies_to?(_note, _other), do: false
end
