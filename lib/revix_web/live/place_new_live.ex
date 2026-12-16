defmodule RevixWeb.PlaceNewLive do
  use RevixWeb, :live_view

  alias Revix.Places
  alias Revix.Places.Place
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.PlaceForm
  alias RevixWeb.Live.PlaceOsm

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
    params = form_params(socket.assigns.form)

    {:noreply,
     PlaceOsm.search(socket, parse_float(params["latitude"]), parse_float(params["longitude"]))}
  end

  def handle_event("select_osm_result", %{"index" => index}, socket),
    do: {:noreply, PlaceOsm.select_result(socket, index, osm_form(socket))}

  def handle_event("toggle_osm_list", _params, socket),
    do: {:noreply, PlaceOsm.toggle_list(socket)}

  def handle_event("sync_osm", _params, socket), do: {:noreply, PlaceOsm.sync(socket)}

  @impl true
  def handle_async(name, result, socket),
    do: {:noreply, PlaceOsm.handle_async(name, result, socket, osm_form(socket))}

  defp osm_form(_socket),
    do: %{place: %Place{}, params: &form_params/1, put: &assign(&1, :form, &2)}

  defp parse_float(""), do: nil
  defp parse_float(nil), do: nil

  defp parse_float(val) do
    case Float.parse(to_string(val)) do
      {f, _} -> f
      :error -> nil
    end
  end

  defp form_params(form), do: PlaceForm.params(form)
end
