defmodule RevixWeb.NoteController do
  use RevixWeb, :controller

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Federation.RemoteEntries
  alias Revix.People.Scope
  alias RevixWeb.ConversationComponents
  alias RevixWeb.RemoteFetchLive

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, note} <- Entries.Notes.get_note_page_entry(id),
         :ok <- authorize_view(conn, note) do
      show_by_format(conn, note, get_format(conn))
    end
  end

  @doc """
  Owner-only: fetches a remote entry from its original again and updates the
  copy here. A failed refetch leaves the copy as it was and says why.
  """
  def refetch(conn, %{"id" => id}) do
    with {:ok, %Entry{origin: :remote} = note} <- remote_note(id) do
      note.uri
      |> RemoteEntries.fetch_entry()
      |> refetched(conn, note)
    end
  end

  defp remote_note(id), do: id |> Entries.Notes.get_note_page_entry() |> remote_only()

  defp remote_only({:ok, %Entry{origin: :remote}} = found), do: found
  defp remote_only(_lookup), do: {:error, :not_found}

  defp refetched({:updated, _entry}, conn, note),
    do: back_to_note(conn, note, :info, gettext("Updated from the original."))

  # The original now answers under another id, which is stored as a new entry.
  defp refetched({:ok, entry}, conn, _note), do: back_to_note(conn, entry, :info, moved())

  defp refetched({:stale, _entry, reason}, conn, note),
    do: back_to_note(conn, note, :error, RemoteFetchLive.error_message(reason))

  defp back_to_note(conn, note, kind, message),
    do: conn |> put_flash(kind, message) |> redirect(to: ~p"/notes/#{note.id}")

  # A note is only as visible as its root entry: a reply under a non-public
  # post must not be reachable directly.
  defp authorize_view(conn, note) do
    note
    |> Entries.Conversations.ancestor_chain()
    |> root_viewable(conn.assigns[:current_scope])
  end

  defp root_viewable({:ok, root, _ancestors}, scope),
    do: if(Entries.can_view?(root, scope), do: :ok, else: {:error, :not_found})

  defp root_viewable({:error, reason}, _scope) when reason in [:draft_deleted, :too_deep],
    do: {:error, :not_found}

  defp root_viewable(_no_root, _scope), do: :ok

  defp show_by_format(conn, %{tombstoned_at: ts} = note, "activity") when not is_nil(ts) do
    activity(conn, to_tombstone_activity(note), status: 410)
  end

  # Someone else's object is served by its own server, never re-served here.
  defp show_by_format(_conn, %{origin: :remote}, "activity"), do: {:error, :not_found}

  defp show_by_format(conn, note, "activity") do
    note
    |> Entries.Conversations.addressed_as_conversation()
    |> to_note_activity(Entries.Conversations.remote_parent(note))
    |> then(&activity(conn, &1))
  end

  defp show_by_format(conn, note, _format) do
    scope = conn.assigns.current_scope

    with {:ok, root, _ancestors} <- Entries.Conversations.ancestor_chain(note),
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
      page_title: gettext("Sign in · %{site}", site: conn.assigns.site.title)
    )
  end

  defp render_note(conn, %Scope{}, note, _root) do
    render(conn, :show,
      note: note,
      person_token: get_session(conn, :person_token),
      page_title:
        page_title(
          title(note, ConversationComponents.author_name(note.author, note.author_uri)),
          conn.assigns.site.title
        )
    )
  end

  defp title(%Entry{type: :checkin}, author), do: gettext("Check-in by %{author}", author: author)

  defp title(%Entry{in_reply_to_uri: nil}, author),
    do: gettext("Note by %{author}", author: author)

  defp title(_note, author), do: gettext("Reply by %{author}", author: author)

  defp moved, do: gettext("The original has moved; it's saved here under its new address.")

  defp gate_root(%Entry{origin: :local} = root), do: root
  defp gate_root(_root), do: nil
end
