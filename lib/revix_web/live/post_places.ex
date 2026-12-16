defmodule RevixWeb.Live.PostPlaces do
  @moduledoc """
  The place picker the new-post and edit-post LiveViews share: searching
  local places, and which result may be added.
  """
  import Phoenix.Component, only: [assign: 2]

  alias Revix.Places

  def search(socket, query),
    do: assign(socket, place_results: matching(String.trim(query)), place_query: query)

  defp matching(""), do: []
  defp matching(query), do: Places.search_local_places(query)

  @doc "The searched place at `uri`, unless it is already chosen."
  def pick(socket, uri) do
    with false <- Enum.any?(socket.assigns.selected_places, &(&1.uri == uri)),
         %{} = place <- Enum.find(socket.assigns.place_results, &(&1.uri == uri)) do
      {:ok, place}
    else
      _ -> :error
    end
  end

  def clear_search(socket), do: assign(socket, place_results: [], place_query: "")
end
