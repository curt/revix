defmodule RevixWeb.PlaceEditLive do
  use RevixWeb, :live_view

  require Logger

  alias Revix.Overpass
  alias Revix.Places
  alias Revix.Places.Place
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.PlaceForm

  @search_radius 500

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Places.get_local_place(id) do
      {:ok, place} ->
        form = Places.change_place_for_edit(place) |> to_form(as: :place)

        {:ok,
         socket
         |> assign(:place, place)
         |> assign(:page_title, gettext("Edit %{name}", name: place.name))
         |> assign_saved_form(form)
         |> assign(:osm_form_type, place.osm_type && to_string(place.osm_type))
         |> assign(:osm_form_id, place.osm_id && to_string(place.osm_id))
         |> assign(:osm_results, [])
         |> assign(:osm_searched, false)
         |> assign(:osm_search_error, false)
         |> assign(:osm_loading, false)
         |> assign(:osm_list_open, true)
         |> assign(:osm_sync_loading, false)
         |> assign(:osm_sync_error, nil)}

      {:error, :not_found} ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Place not found."))
         |> redirect(to: ~p"/places")}
    end
  end

  @impl true
  # A linked place's form has no OSM type and ID inputs, so its params leave
  # them out; keep the linked element rather than hiding Sync.
  def handle_event("validate", %{"place" => params}, socket) do
    form =
      socket.assigns.place
      |> Places.change_place_update(PlaceForm.permitted(params, [:slug]))
      |> Map.put(:action, :validate)
      |> to_form(as: :place)

    {:noreply,
     socket
     |> assign_form(form)
     |> assign(:osm_form_type, Map.get(params, "osm_type", socket.assigns.osm_form_type))
     |> assign(:osm_form_id, Map.get(params, "osm_id", socket.assigns.osm_form_id))}
  end

  def handle_event("save", %{"place" => params}, socket) do
    case Places.update_local_place(
           socket.assigns.place,
           PlaceForm.permitted(params, [:slug]),
           &CanonicalRoutes.place_uri/1,
           &CanonicalRoutes.place_url/1,
           &CanonicalRoutes.checkin_uri/1,
           &CanonicalRoutes.checkin_url/1
         ) do
      {:ok, updated_place} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Place updated."))
         |> redirect(to: place_path(updated_place))}

      {:error, changeset} ->
        {:noreply,
         assign_form(socket, changeset |> Map.put(:action, :update) |> to_form(as: :place))}
    end
  end

  def handle_event("search_nearby", _params, socket) do
    place = socket.assigns.place
    {lon, lat} = place.coordinates.coordinates

    {:noreply,
     socket
     |> assign(:osm_results, [])
     |> assign(:osm_searched, true)
     |> assign(:osm_loading, true)
     |> assign(:osm_list_open, true)
     |> start_async(:osm_search, fn -> Places.search_nearby_osm(lat, lon, @search_radius) end)}
  end

  def handle_event("select_osm_result", %{"index" => index_str}, socket) do
    with {:ok, index} <- parse_index(index_str),
         result when not is_nil(result) <- Enum.at(socket.assigns.osm_results, index) do
      current_params = form_params(socket.assigns.form)

      form =
        Place.create_changeset(socket.assigns.place, %{
          current_params
          | "osm_type" => to_string(result.osm_type),
            "osm_id" => to_string(result.osm_id)
        })
        |> to_form(as: :place)

      {:noreply,
       socket
       |> assign_form(form)
       |> assign(:osm_form_type, to_string(result.osm_type))
       |> assign(:osm_form_id, to_string(result.osm_id))
       |> assign(:osm_list_open, false)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_osm_list", _params, socket) do
    {:noreply, assign(socket, :osm_list_open, not socket.assigns.osm_list_open)}
  end

  def handle_event("unlink_osm", _params, socket) do
    case Places.unlink_place_osm(socket.assigns.place) do
      {:ok, updated_place} ->
        {:noreply,
         socket
         |> assign(:place, updated_place)
         |> assign_saved_form(
           Places.change_place_for_edit(updated_place) |> to_form(as: :place),
           unlinked_form(updated_place, socket.assigns.form)
         )
         |> assign(:osm_form_type, nil)
         |> assign(:osm_form_id, nil)
         |> assign(:osm_results, [])
         |> assign(:osm_searched, false)
         |> assign(:osm_loading, false)
         |> assign(:osm_list_open, true)
         |> assign(:osm_sync_loading, false)
         |> assign(:osm_sync_error, nil)
         |> cancel_async(:osm_search)
         |> cancel_async(:osm_sync)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to unlink OSM."))}
    end
  end

  def handle_event("sync_osm", _params, socket) do
    osm_type_str = socket.assigns.osm_form_type
    osm_id_str = socket.assigns.osm_form_id

    with true <- osm_type_str not in [nil, ""],
         true <- osm_id_str not in [nil, ""],
         {:ok, osm_type} <- parse_osm_type(osm_type_str),
         {osm_id, ""} <- Integer.parse(osm_id_str) do
      {:noreply,
       socket
       |> assign(:osm_sync_loading, true)
       |> assign(:osm_sync_error, nil)
       |> start_async(:osm_sync, fn -> Overpass.fetch_element(osm_type, osm_id) end)}
    else
      _ -> {:noreply, socket}
    end
  end

  @impl true
  # Unlinking cancels any search or sync still running for the old link.
  def handle_async(_name, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:osm_search, {:ok, osm_result}, socket) do
    {osm_results, search_error} = osm_results_and_error(osm_result)

    {:noreply,
     socket
     |> assign(:osm_results, osm_results)
     |> assign(:osm_search_error, search_error)
     |> assign(:osm_loading, false)}
  end

  def handle_async(:osm_search, {:exit, reason}, socket) do
    log_task_exit(reason)
    {:noreply, assign(socket, :osm_loading, false)}
  end

  def handle_async(:osm_sync, {:ok, {:ok, osm}}, socket) do
    params = socket.assigns.form |> form_params() |> Places.merge_osm_sync(osm)
    form = socket.assigns.place |> Place.create_changeset(params) |> to_form(as: :place)
    {:noreply, socket |> assign_form(form) |> osm_synced(nil)}
  end

  def handle_async(:osm_sync, {:ok, {:error, :not_found}}, socket),
    do: {:noreply, osm_synced(socket, gettext("OSM element not found. Check the type and ID."))}

  def handle_async(:osm_sync, {:ok, {:error, _}}, socket),
    do: {:noreply, osm_synced(socket, gettext("Failed to fetch from OSM. Try again later."))}

  def handle_async(:osm_sync, {:exit, reason}, socket) do
    log_task_exit(reason)
    {:noreply, osm_synced(socket, "OSM request failed unexpectedly.")}
  end

  defp osm_synced(socket, error),
    do: assign(socket, osm_sync_loading: false, osm_sync_error: error)

  defp osm_results_and_error({:ok, results}), do: {results, false}
  defp osm_results_and_error({:error, _reason}), do: {[], true}

  defp log_task_exit(reason),
    do: Logger.warning("[#{inspect(__MODULE__)}] task exited: #{inspect(reason)}")

  defp form_params(form), do: PlaceForm.params(form, [:slug])

  # Unlinking saves without leaving the page, and choosing an OSM result or
  # syncing fills fields without typing, so the UnsavedChanges hook reads
  # `pending_edits` instead of counting keystrokes.
  defp assign_saved_form(socket, saved), do: assign_saved_form(socket, saved, saved)

  defp assign_saved_form(socket, saved, form) do
    socket |> assign(:saved_params, form_params(saved)) |> assign_form(form)
  end

  # Unlinking saves only the OSM link, so other edits typed so far stay.
  defp unlinked_form(place, form) do
    params = %{form_params(form) | "osm_type" => "", "osm_id" => ""}
    place |> Place.create_changeset(params) |> to_form(as: :place)
  end

  defp assign_form(socket, form) do
    assign(socket, form: form, pending_edits: form_params(form) != socket.assigns.saved_params)
  end

  defp parse_index(value) do
    case Integer.parse(value) do
      {index, ""} when index >= 0 -> {:ok, index}
      _ -> :error
    end
  end

  defp parse_osm_type("node"), do: {:ok, :node}
  defp parse_osm_type("way"), do: {:ok, :way}
  defp parse_osm_type("relation"), do: {:ok, :relation}
  defp parse_osm_type(_), do: :error
end
