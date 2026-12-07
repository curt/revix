defmodule RevixWeb.NoteController do
  use RevixWeb, :controller

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.People.Scope
  alias RevixWeb.ConversationLive

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, note} <- Entries.Notes.get_note_page_entry(id) do
      show_by_format(conn, note, get_format(conn))
    end
  end

  defp show_by_format(conn, %{tombstoned_at: ts} = note, "activity") when not is_nil(ts) do
    activity(conn, to_tombstone_activity(note), status: 410)
  end

  # Someone else's object is served by its own server, never re-served here.
  defp show_by_format(_conn, %{origin: :remote}, "activity"), do: {:error, :not_found}

  defp show_by_format(conn, note, "activity") do
    activity(conn, to_note_activity(note, Entries.Notes.remote_parent(note)))
  end

  defp show_by_format(conn, note, _format) do
    scope = conn.assigns.current_scope

    with {:ok, root, _ancestors} <- Entries.Notes.ancestor_chain(note),
         :ok <- Entries.authorize_view(root, scope) do
      render_note(conn, scope, note, root)
    end
  end

  # Signed-out visitors see a sign-in prompt, never the reply itself. Only a
  # local entry's one-line header shows, so nothing remote reaches them.
  defp render_note(conn, nil, note, root) do
    render(conn, :gate,
      root: gate_root(root),
      sign_in_path: ~p"/people/signin?#{[return_to: ~p"/notes/#{note.id}"]}",
      page_title: "Sign in · #{conn.assigns.site.title}"
    )
  end

  defp render_note(conn, %Scope{}, note, _root) do
    render(conn, :show,
      note: note,
      person_token: get_session(conn, :person_token),
      page_title:
        "#{title_noun(note)} by #{ConversationLive.author_name(note.author, note.author_uri)} · #{conn.assigns.site.title}"
    )
  end

  defp title_noun(%Entry{type: :checkin}), do: "Checkin"
  defp title_noun(%Entry{in_reply_to_uri: nil}), do: "Note"
  defp title_noun(_note), do: "Reply"

  defp gate_root(%Entry{origin: :local} = root), do: root
  defp gate_root(_root), do: nil
end
