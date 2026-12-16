defmodule RevixWeb.PlaceEditLive do
  use RevixWeb, :live_view

  alias Revix.Places
  alias Revix.Places.Place
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.PlaceForm
  alias RevixWeb.Live.PlaceOsm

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
    {lon, lat} = socket.assigns.place.coordinates.coordinates
    {:noreply, PlaceOsm.search(socket, lat, lon)}
  end

  def handle_event("select_osm_result", %{"index" => index}, socket),
    do: {:noreply, PlaceOsm.select_result(socket, index, osm_form(socket))}

  def handle_event("toggle_osm_list", _params, socket),
    do: {:noreply, PlaceOsm.toggle_list(socket)}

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

  def handle_event("sync_osm", _params, socket), do: {:noreply, PlaceOsm.sync(socket)}

  @impl true
  def handle_async(name, result, socket),
    do: {:noreply, PlaceOsm.handle_async(name, result, socket, osm_form(socket))}

  defp osm_form(socket),
    do: %{place: socket.assigns.place, params: &form_params/1, put: &assign_form/2}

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
end
