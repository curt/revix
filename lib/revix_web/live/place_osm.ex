defmodule RevixWeb.Live.PlaceOsm do
  @moduledoc """
  The OpenStreetMap panel the new-place and edit-place LiveViews share:
  searching nearby elements, linking one, and syncing the form from it.

  `form` names what differs between them: `:place`, the place the form
  edits; `:params`, reading the form's params; and `:put`, assigning a form.
  """
  use Gettext, backend: RevixWeb.Gettext

  import Phoenix.Component, only: [assign: 2, assign: 3, to_form: 2]
  import Phoenix.LiveView, only: [start_async: 3]

  require Logger

  alias Revix.Ecto.OsmElementType
  alias Revix.Overpass
  alias Revix.Places
  alias Revix.Places.Place

  @search_radius 500

  @doc "Searches elements near `lat`, `lon`; nil coordinates do nothing."
  def search(socket, lat, lon) when is_number(lat) and is_number(lon) do
    socket
    |> assign(osm_results: [], osm_searched: true, osm_loading: true, osm_list_open: true)
    |> start_async(:osm_search, fn -> Places.search_nearby_osm(lat, lon, @search_radius) end)
  end

  def search(socket, _lat, _lon), do: socket

  @doc "Links the search result at `index` in the form."
  def select_result(socket, index, form) do
    with {index, ""} when index >= 0 <- Integer.parse(index),
         %{} = result <- Enum.at(socket.assigns.osm_results, index) do
      type = to_string(result.osm_type)
      id = to_string(result.osm_id)
      params = %{form.params.(socket.assigns.form) | "osm_type" => type, "osm_id" => id}

      socket
      |> form.put.(changeset_form(form.place, params))
      |> assign(osm_form_type: type, osm_form_id: id, osm_list_open: false)
    else
      _ -> socket
    end
  end

  def toggle_list(socket), do: assign(socket, :osm_list_open, not socket.assigns.osm_list_open)

  @doc "Fetches the linked element to fill the form from."
  def sync(socket) do
    with {:ok, type} <- OsmElementType.cast(socket.assigns.osm_form_type),
         {id, ""} <- Integer.parse(socket.assigns.osm_form_id || "") do
      socket
      |> assign(osm_sync_loading: true, osm_sync_error: nil)
      |> start_async(:osm_sync, fn -> Overpass.fetch_element(type, id) end)
    else
      _ -> socket
    end
  end

  @doc "Takes a search or sync result into the socket."
  def handle_async(name, result, socket, form)

  # Unlinking cancels any search or sync still running for the old link.
  def handle_async(_name, {:exit, {:shutdown, :cancel}}, socket, _form), do: socket

  def handle_async(:osm_search, {:ok, {:ok, results}}, socket, _form),
    do: assign(socket, osm_results: results, osm_search_error: false, osm_loading: false)

  def handle_async(:osm_search, {:ok, {:error, _reason}}, socket, _form),
    do: assign(socket, osm_results: [], osm_search_error: true, osm_loading: false)

  def handle_async(:osm_search, {:exit, reason}, socket, _form) do
    log_exit(reason)
    assign(socket, :osm_loading, false)
  end

  def handle_async(:osm_sync, {:ok, {:ok, osm}}, socket, form) do
    params = socket.assigns.form |> form.params.() |> Places.merge_osm_sync(osm)
    socket |> form.put.(changeset_form(form.place, params)) |> synced(nil)
  end

  def handle_async(:osm_sync, {:ok, {:error, :not_found}}, socket, _form),
    do: synced(socket, gettext("OSM element not found. Check the type and ID."))

  def handle_async(:osm_sync, {:ok, {:error, _}}, socket, _form),
    do: synced(socket, gettext("Failed to fetch from OSM. Try again later."))

  def handle_async(:osm_sync, {:exit, reason}, socket, _form) do
    log_exit(reason)
    synced(socket, "OSM request failed unexpectedly.")
  end

  defp changeset_form(place, params),
    do: place |> Place.create_changeset(params) |> to_form(as: :place)

  defp synced(socket, error), do: assign(socket, osm_sync_loading: false, osm_sync_error: error)

  defp log_exit(reason),
    do: Logger.warning("[#{inspect(__MODULE__)}] task exited: #{inspect(reason)}")
end
