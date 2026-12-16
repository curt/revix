defmodule RevixWeb.PlaceNewLive do
  use RevixWeb, :live_view

  require Logger

  alias Revix.Overpass
  alias Revix.Places
  alias Revix.Places.Place
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.PlaceForm

  @search_radius 500

  @impl true
  def mount(_params, _session, socket) do
    form = Places.change_place() |> to_form(as: :place)

    {:ok,
     socket
     |> assign(:page_title, gettext("New place"))
     |> assign(:form, form)
     |> assign(:osm_form_type, nil)
     |> assign(:osm_form_id, nil)
     |> assign(:osm_results, [])
     |> assign(:osm_searched, false)
     |> assign(:osm_search_error, false)
     |> assign(:osm_loading, false)
     |> assign(:osm_list_open, true)
     |> assign(:osm_sync_loading, false)
     |> assign(:osm_sync_error, nil)}
  end

  @impl true
  def handle_event("validate", %{"place" => params}, socket) do
    form =
      params
      |> Places.change_new_place()
      |> Map.put(:action, :validate)
      |> to_form(as: :place)

    {:noreply,
     socket
     |> assign(:form, form)
     |> assign(:osm_form_type, params["osm_type"])
     |> assign(:osm_form_id, params["osm_id"])}
  end

  def handle_event("locate", %{"lat" => lat, "lon" => lon, "accuracy" => _accuracy}, socket) do
    current_params = form_params(socket.assigns.form)

    form =
      if current_params["latitude"] not in ["", nil] or
           current_params["longitude"] not in ["", nil] do
        socket.assigns.form
      else
        %{current_params | "latitude" => lat, "longitude" => lon}
        |> Places.change_new_place()
        |> to_form(as: :place)
      end

    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("save", %{"place" => params}, socket) do
    case Places.create_local_place(
           params,
           &CanonicalRoutes.place_uri/1,
           &CanonicalRoutes.place_url/1
         ) do
      {:ok, new_place} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Place created."))
         |> redirect(to: place_path(new_place))}

      {:error, changeset} ->
        {:noreply,
         assign(socket, :form, changeset |> Map.put(:action, :insert) |> to_form(as: :place))}
    end
  end

  def handle_event("search_nearby", _params, socket) do
    current_params = form_params(socket.assigns.form)
    lat = parse_float(current_params["latitude"])
    lon = parse_float(current_params["longitude"])

    if lat && lon do
      {:noreply,
       socket
       |> assign(:osm_results, [])
       |> assign(:osm_searched, true)
       |> assign(:osm_loading, true)
       |> assign(:osm_list_open, true)
       |> start_async(:osm_search, fn -> Places.search_nearby_osm(lat, lon, @search_radius) end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_osm_result", %{"index" => index_str}, socket) do
    with {:ok, index} <- parse_index(index_str),
         result when not is_nil(result) <- Enum.at(socket.assigns.osm_results, index) do
      current_params = form_params(socket.assigns.form)

      form =
        Place.create_changeset(%Place{}, %{
          current_params
          | "osm_type" => to_string(result.osm_type),
            "osm_id" => to_string(result.osm_id)
        })
        |> to_form(as: :place)

      {:noreply,
       socket
       |> assign(:form, form)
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
    form = %Place{} |> Place.create_changeset(params) |> to_form(as: :place)
    {:noreply, socket |> assign(:form, form) |> osm_synced(nil)}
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

  defp parse_float(""), do: nil
  defp parse_float(nil), do: nil

  defp parse_float(val) do
    case Float.parse(to_string(val)) do
      {f, _} -> f
      :error -> nil
    end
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

  defp form_params(form), do: PlaceForm.params(form)
end
