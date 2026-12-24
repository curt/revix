defmodule RevixWeb.Live.EntryDeletion do
  @moduledoc """
  Deleting an entry from its edit page: a published one is tombstoned so
  followers hear of it, a draft is removed outright with its replies. Then back to the
  author's page.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3, redirect: 2]
  import RevixWeb.LocalizedPaths, only: [person_path: 1]

  alias Revix.Entries
  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry

  @doc "Whether deleting `entry` also deletes replies its author can see."
  def deletes_replies?(%Entry{} = entry),
    do:
      Entry.draft?(entry) and
        Enum.any?(Conversations.notes_below(entry), &is_nil(&1.tombstoned_at))

  @doc "`messages` holds the translated `:deleted` and `:failed` flashes."
  def confirm(socket, entry, published?, messages) do
    entry
    |> delete(published?)
    |> after_delete(socket, messages)
  end

  defp delete(entry, true), do: Entries.tombstone_entry(entry)
  defp delete(entry, false), do: Entries.delete_entry(entry)

  defp after_delete({:ok, _}, socket, messages) do
    socket
    |> put_flash(:info, messages.deleted)
    |> redirect(to: person_path(socket.assigns.current_scope.person))
  end

  defp after_delete({:error, _}, socket, messages) do
    socket
    |> assign(:pending_delete, false)
    |> put_flash(:error, messages.failed)
  end
end
