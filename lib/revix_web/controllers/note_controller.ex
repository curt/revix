defmodule RevixWeb.NoteController do
  use RevixWeb, :controller

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Repo

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, note} <- Entries.Notes.get_note_with_author(id) do
      show_by_format(conn, note, get_format(conn))
    end
  end

  defp show_by_format(conn, %{tombstoned_at: ts} = note, "activity") when not is_nil(ts) do
    activity(conn, to_tombstone_activity(note), status: 410)
  end

  defp show_by_format(conn, note, "activity") do
    activity(conn, to_note_activity(note))
  end

  defp show_by_format(conn, note, _format) do
    with {:ok, root, _ancestors} <- Entries.Notes.ancestor_chain(note) do
      redirect(conn, to: "#{thread_path(root)}#comment-#{note.id}")
    end
  end

  defp thread_path(%Entry{type: :checkin} = checkin),
    do: checkin |> Repo.preload(:place) |> checkin_path()

  defp thread_path(%Entry{type: :post} = post), do: post_path(post)
end
