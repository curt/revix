defmodule RevixWeb.EntryHistoryController do
  use RevixWeb, :controller

  alias Revix.Entries
  alias Revix.EntryRevisions
  alias Revix.Repo

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, entry} <- Entries.get_entry(id),
         :ok <- Entries.authorize_view(entry, conn.assigns.current_scope),
         {:ok, history} <- entry |> live_history() |> history_ok_or_not_found() do
      render(conn,
        entry: Repo.preload(entry, entry_images: :image),
        history: history,
        page_title: "History · #{conn.assigns.site.title}"
      )
    end
  end

  defp live_history(%{tombstoned_at: nil} = entry), do: EntryRevisions.history(entry)
  defp live_history(_entry), do: []

  defp history_ok_or_not_found([]), do: {:error, :not_found}
  defp history_ok_or_not_found(history), do: {:ok, history}
end
