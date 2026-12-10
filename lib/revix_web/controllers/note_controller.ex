defmodule RevixWeb.NoteController do
  use RevixWeb, :controller

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Federation.RemoteEntries
  alias Revix.People.Scope
  alias RevixWeb.ConversationLive
  alias RevixWeb.RemoteFetchLive

  action_fallback RevixWeb.FallbackController

  @moved "The original has moved; it's saved here under its new address."

  @max_thread_depth 50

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
    do: back_to_note(conn, note, :info, "Updated from the original.")

  # The original now answers under another id, which is stored as a new entry.
  defp refetched({:ok, entry}, conn, _note), do: back_to_note(conn, entry, :info, @moved)

  defp refetched({:stale, _entry, reason}, conn, note),
    do: back_to_note(conn, note, :error, RemoteFetchLive.error_message(reason))

  defp back_to_note(conn, note, kind, message),
    do: conn |> put_flash(kind, message) |> redirect(to: ~p"/notes/#{note.id}")

  # A note is only as visible as its root entry (checkin or post): a comment
  # on a non-public post must not be reachable directly. The walk is bounded
  # like the redirect walk below: federated notes can form cycles.
  defp authorize_view(conn, note) do
    case walk_to_root(note.in_reply_to_uri, @max_thread_depth) do
      {:ok, root} ->
        if Entries.visible_to?(root, conn.assigns[:current_scope]),
          do: :ok,
          else: {:error, :not_found}

      _ ->
        :ok
    end
  end

  # Federated notes can form cycles or very long chains, so the walk gives up
  # after @max_thread_depth lookups.
  defp walk_to_root(nil, _hops_left), do: {:error, :not_found}
  defp walk_to_root(_uri, 0), do: {:error, :not_found}

  defp walk_to_root(uri, hops_left) do
    uri
    |> Entries.get_entry_by_uri()
    |> root_or_parent(hops_left - 1)
  end

  defp root_or_parent({:ok, %Entry{type: type} = root}, _hops_left)
       when type in [:checkin, :post],
       do: {:ok, root}

  defp root_or_parent({:ok, %Entry{in_reply_to_uri: parent_uri}}, hops_left),
    do: walk_to_root(parent_uri, hops_left)

  defp root_or_parent(error, _hops_left), do: error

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
