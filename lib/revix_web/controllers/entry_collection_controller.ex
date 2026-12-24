defmodule RevixWeb.EntryCollectionController do
  use RevixWeb, :controller

  alias Revix.Entries
  alias Revix.Likes

  action_fallback RevixWeb.FallbackController

  def likes(conn, %{"id" => id}) do
    with {:ok, entry} <- get_visible_entry(conn, id) do
      likes = Likes.get_active_likes_for_entry(entry.uri)
      items = Enum.map(likes, & &1.like_uri)

      activity(conn, %{
        "type" => "OrderedCollection",
        "id" => current_url(conn),
        "totalItems" => length(items),
        "orderedItems" => items
      })
    end
  end

  def replies(conn, %{"id" => id}) do
    with {:ok, entry} <- get_visible_entry(conn, id) do
      replies = Entries.Notes.get_replies_for_entry(entry.uri)
      items = Enum.map(replies, & &1.uri)

      activity(conn, %{
        "type" => "OrderedCollection",
        "id" => current_url(conn),
        "totalItems" => length(items),
        "orderedItems" => items
      })
    end
  end

  # Fetchers have no scope, so only collections under public entries show.
  defp get_visible_entry(conn, id) do
    scope = conn.assigns[:current_scope]

    with {:ok, entry} <- Entries.get_entry(id),
         :ok <- Entries.authorize_view(entry, scope) do
      entry
      |> Entries.Conversations.ancestor_chain()
      |> root_viewable?(entry, scope)
      |> found(entry)
    end
  end

  defp root_viewable?({:ok, root, _ancestors}, _entry, scope), do: Entries.can_view?(root, scope)

  defp root_viewable?({:error, reason}, _entry, _scope)
       when reason in [:draft_deleted, :too_deep],
       do: false

  defp root_viewable?(_no_root, entry, scope), do: Entries.can_view?(entry, scope)

  defp found(true, entry), do: {:ok, entry}
  defp found(false, _entry), do: {:error, :not_found}
end
