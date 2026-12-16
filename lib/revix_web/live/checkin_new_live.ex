defmodule RevixWeb.CheckinNewLive do
  use RevixWeb, :live_view

  alias RevixWeb.Live.EntryForm
  alias RevixWeb.Live.TagForm
  alias RevixWeb.Locale

  alias Revix.People.Scope

  require Logger

  import RevixWeb.Live.EntryHelpers

  alias Revix.Entries
  alias Revix.Places
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.PlaceLookup

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    socket =
      socket
      |> assign(:page_title, gettext("New check-in"))
      |> assign(:checkin_form, Entries.change_checkin(scope.role) |> to_form(as: :checkin))
      |> assign(:place_changeset, Places.change_place())
      |> assign(:place_results, [])
      |> assign(:place_searched, false)
      |> assign(:place_loading, false)
      |> assign(:place_search_error, false)
      |> assign(:place_task_ref, nil)
      |> assign(:place_list_open, true)
      |> assign(:selected_place, nil)
      |> assign(:place_mode, :none)
      |> assign(:companions, [])
      |> assign(:companion_query, "")
      |> assign(:companion_results, [])
      |> assign(:timezones, Tzdata.zone_list() |> Enum.sort())
      |> assign(:visibility_options, visibility_options())
      |> assign(:can_create_place, Scope.contributor?(scope))
      |> assign(:can_edit_place_coords, Scope.owner?(scope))
      |> assign(:upload_captions, %{})
      |> assign(:upload_order, [])
      |> assign(:show_publish_modal, false)
      |> EntryForm.attach_companions(:draft)
      |> TagForm.attach_tags(:draft)
      |> EntryForm.attach_photos(:new)
      |> EntryForm.attach_dialogs()
      |> assign(:pending_publish_params, nil)
      |> allow_upload(:images,
        accept: ~w(.jpg .jpeg .gif .png .webp),
        max_entries: 10,
        max_file_size: 20_000_000
      )

    {:ok, socket}
  end

  @impl true
  def handle_event("locate", %{"lat" => lat, "lon" => lon, "accuracy" => accuracy}, socket) do
    lat = to_float(lat)
    lon = to_float(lon)
    accuracy = to_float(accuracy)

    db_results = Places.search_nearby_db(lat, lon, accuracy)

    task =
      Task.async(fn ->
        {:osm_results, Places.search_nearby_osm(lat, lon, accuracy), db_results}
      end)

    existing = socket.assigns.place_changeset.changes

    place_changeset =
      if existing[:latitude] || existing[:longitude] do
        socket.assigns.place_changeset
      else
        attrs = %{"latitude" => lat, "longitude" => lon}
        attrs = if name = existing[:name], do: Map.put(attrs, "name", name), else: attrs
        Places.change_place(attrs)
      end

    {:noreply,
     socket
     |> assign(:place_results, db_results)
     |> assign(:place_searched, true)
     |> assign(:place_loading, true)
     |> assign(:place_task_ref, task.ref)
     |> assign(:place_list_open, true)
     |> assign(:place_changeset, place_changeset)}
  end

  def handle_event("set_defaults", %{"local_datetime" => dt, "timezone" => tz}, socket) do
    role = socket.assigns.current_scope.role

    form =
      Entries.change_checkin(role, %{"starts_at_local" => dt, "starts_tz" => tz})
      |> to_form(as: :checkin)

    {:noreply, assign(socket, :checkin_form, form)}
  end

  def handle_event("select_place", %{"index" => index_str}, socket) do
    with {:ok, index} <- parse_index(index_str),
         selected when not is_nil(selected) <- Enum.at(socket.assigns.place_results, index) do
      {:noreply,
       assign(socket, selected_place: selected, place_mode: :selected, place_list_open: false)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_place_list", _params, socket) do
    {:noreply, assign(socket, :place_list_open, not socket.assigns.place_list_open)}
  end

  def handle_event("select_manual", _params, socket) do
    if socket.assigns.can_create_place do
      {:noreply, assign(socket, selected_place: nil, place_mode: :manual, place_list_open: false)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("validate", params, socket) do
    role = socket.assigns.current_scope.role

    checkin_form =
      Entries.change_checkin(role, params["checkin"] || %{})
      |> Map.put(:action, :validate)
      |> to_form(as: :checkin)

    place_changeset =
      case params["place_manual"] do
        nil ->
          socket.assigns.place_changeset

        place_params ->
          action = if socket.assigns.place_mode == :manual, do: :validate, else: nil
          Places.change_place(place_params) |> Map.put(:action, action)
      end

    {:noreply,
     socket
     |> assign(:checkin_form, checkin_form)
     |> assign(:place_changeset, place_changeset)}
  end

  def handle_event(
        "update_caption",
        %{"_target" => [_, ref], "photo_caption" => captions_map},
        socket
      ) do
    value = Map.get(captions_map, ref, "")

    captions =
      Map.update(
        socket.assigns.upload_captions,
        ref,
        %{caption: value, alt: ""},
        &Map.put(&1, :caption, value)
      )

    {:noreply, assign(socket, :upload_captions, captions)}
  end

  def handle_event(
        "submit",
        %{"checkin" => checkin_params, "action" => "publish"} = params,
        socket
      ) do
    place_params = params["place_manual"] || %{}

    case validate_publish(clear_publish(socket), checkin_params, place_params) do
      {:ok, socket} ->
        {:noreply,
         assign(socket,
           show_publish_modal: true,
           pending_publish_params: %{checkin: checkin_params, place: place_params}
         )}

      {:error, socket} ->
        {:noreply, socket}
    end
  end

  def handle_event("submit", %{"checkin" => checkin_params, "action" => "view"} = params, socket) do
    do_create_checkin(socket, checkin_params, params["place_manual"] || %{}, :view)
  end

  def handle_event("submit", %{"checkin" => checkin_params} = params, socket) do
    do_create_checkin(socket, checkin_params, params["place_manual"] || %{}, :draft)
  end

  def handle_event(
        "confirm_publish",
        _params,
        %{assigns: %{pending_publish_params: %{checkin: checkin, place: place}}} = socket
      ) do
    case validate_publish(clear_publish(socket), checkin, place) do
      {:ok, socket} -> do_create_checkin(socket, checkin, place, :publish)
      {:error, socket} -> {:noreply, socket}
    end
  end

  def handle_event("confirm_publish", _params, socket), do: {:noreply, socket}

  defp do_create_checkin(socket, checkin_params, place_params, mode) do
    case resolve_place(socket, place_params) do
      {:ok, place} -> create_checkin_at_place(socket, place, checkin_params, mode)
      {:error, reason} -> {:noreply, show_place_error(socket, reason)}
    end
  end

  defp create_checkin_at_place(socket, place, checkin_params, mode) do
    scope = socket.assigns.current_scope
    companion_uris = Enum.map(socket.assigns.companions, & &1.uri)

    case Entries.create_local_checkin_with_companions(
           scope,
           place,
           checkin_params,
           &CanonicalRoutes.checkin_uri/1,
           &CanonicalRoutes.checkin_url/2,
           companion_uris,
           enqueue_delivery: false,
           mode: entries_mode(mode)
         ) do
      {:ok, checkin} -> checkin_created(socket, checkin, mode)
      {:error, changeset} -> {:noreply, show_checkin_errors(socket, changeset)}
    end
  end

  defp checkin_created(socket, checkin, mode) do
    consume_uploads(socket, checkin.id, socket.assigns.current_scope.person.uri)
    TagForm.save_tags(socket, checkin)
    maybe_enqueue_create(mode, checkin)

    {:noreply,
     socket
     |> put_flash(:info, saved_flash(mode))
     |> redirect(to: save_destination(mode, checkin))}
  end

  defp maybe_enqueue_create(:publish, checkin), do: Entries.enqueue_delivery(checkin, "Create")
  defp maybe_enqueue_create(_mode, _checkin), do: :ok

  defp saved_flash(:publish), do: gettext("Check-in published.")
  defp saved_flash(_mode), do: gettext("Draft saved.")

  defp clear_publish(socket),
    do: assign(socket, show_publish_modal: false, pending_publish_params: nil)

  defp validate_publish(socket, checkin_params, place_params) do
    checkin = Entries.change_checkin(socket.assigns.current_scope.role, checkin_params)

    with {:ok, source} <- place_source(socket, place_params),
         :ok <- validate_place_source(source) do
      checked_checkin(socket, checkin)
    else
      {:error, reason} ->
        {:error, socket |> assign_checkin_form(checkin) |> show_place_error(reason)}
    end
  end

  defp checked_checkin(socket, %Ecto.Changeset{valid?: true}), do: {:ok, socket}
  defp checked_checkin(socket, changeset), do: {:error, show_checkin_errors(socket, changeset)}

  defp assign_checkin_form(socket, changeset),
    do:
      assign(
        socket,
        :checkin_form,
        changeset |> Map.put(:action, :insert) |> to_form(as: :checkin)
      )

  defp show_checkin_errors(socket, changeset) do
    field = Enum.find([:starts_at_local, :starts_tz], &Keyword.has_key?(changeset.errors, &1))

    socket
    |> assign_checkin_form(changeset)
    |> focus_checkin_error(if(field, do: "checkin_#{field}"))
  end

  defp show_place_error(socket, :search_loading) do
    put_flash(
      socket,
      :error,
      gettext("Still searching for nearby places — pick one when the list appears.")
    )
  end

  defp show_place_error(socket, :unauthorized) do
    socket
    |> put_flash(:error, gettext("You do not have permission to create places."))
    |> assign(place_mode: :none, selected_place: nil)
    |> focus_checkin_error("locate-btn")
  end

  defp show_place_error(socket, :no_place_selected) do
    socket
    |> put_flash(:error, gettext("Please select a place before submitting."))
    |> assign(:place_list_open, true)
    |> focus_checkin_error("locate-btn")
  end

  defp show_place_error(socket, :not_found) do
    socket
    |> assign(place_mode: :none, selected_place: nil)
    |> show_place_error(:no_place_selected)
  end

  defp show_place_error(socket, %Ecto.Changeset{} = changeset) do
    field = Enum.find([:name, :latitude, :longitude], &Keyword.has_key?(changeset.errors, &1))
    id = if field, do: "place_manual_#{field}", else: "locate-btn"

    socket
    |> assign(:place_changeset, Map.put(changeset, :action, :insert))
    |> focus_checkin_error(id)
  end

  defp focus_checkin_error(socket, nil), do: socket
  defp focus_checkin_error(socket, id), do: push_event(socket, "focus-element", %{id: id})

  defp save_destination(:draft, checkin),
    do: Locale.localize_path(~o"/checkins/#{checkin.id}/edit")

  defp save_destination(_mode, checkin), do: checkin_path(checkin)

  # View saves a draft, then shows it.
  defp entries_mode(:view), do: :draft
  defp entries_mode(mode), do: mode

  # Fresh search results drop a selected place that's no longer among them.
  defp revalidate_selected_place(%{assigns: %{place_mode: :selected}} = socket, db, osm) do
    socket.assigns.selected_place
    |> place_listed?(db, osm)
    |> keep_or_clear_selection(socket)
  end

  defp revalidate_selected_place(socket, _db_results, _osm_results), do: socket

  defp place_listed?(%{source: :db} = selected, db_results, _osm_results),
    do: Enum.any?(db_results, &(&1.id == selected.id))

  defp place_listed?(%{source: :osm} = selected, _db_results, osm_results),
    do:
      Enum.any?(osm_results, &(&1.osm_type == selected.osm_type && &1.osm_id == selected.osm_id))

  defp keep_or_clear_selection(true, socket), do: socket

  defp keep_or_clear_selection(false, socket),
    do: assign(socket, place_mode: :none, selected_place: nil, place_list_open: true)

  @impl true
  def handle_info({ref, {:osm_results, osm_result, db_results}}, socket)
      when is_reference(ref) do
    if socket.assigns.place_task_ref == ref do
      Process.demonitor(ref, [:flush])
      {osm_results, search_error} = osm_results_and_error(osm_result)
      merged = Places.merge_place_results(db_results, osm_results)

      socket =
        socket
        |> assign(:place_results, merged)
        |> assign(:place_loading, false)
        |> assign(:place_search_error, search_error)
        |> assign(:place_task_ref, nil)

      {:noreply, revalidate_selected_place(socket, db_results, osm_results)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, socket) do
    log_task_exit(reason)

    if socket.assigns.place_task_ref == ref do
      {:noreply,
       socket
       |> assign(:place_loading, false)
       |> assign(:place_task_ref, nil)}
    else
      {:noreply, socket}
    end
  end

  defp osm_results_and_error({:ok, results}), do: {results, false}
  defp osm_results_and_error({:error, _reason}), do: {[], true}

  defp log_task_exit(:normal), do: :ok

  defp log_task_exit(reason) do
    Logger.warning("[#{inspect(__MODULE__)}] task exited: #{inspect(reason)}")
  end

  attr :changeset, Ecto.Changeset, required: true
  attr :can_edit_coords, :boolean, required: true

  defp manual_place_fields(assigns) do
    ~H"""
    <div class="mt-2">
      <.input
        id="place_manual_name"
        name="place_manual[name]"
        type="text"
        label={gettext("Place Name")}
        value={@changeset.changes[:name] || ""}
        errors={
          if @changeset.action do
            @changeset.errors |> Keyword.get_values(:name) |> Enum.map(&elem(&1, 0))
          else
            []
          end
        }
      />
      <div class="sm:flex sm:gap-4">
        <div class="sm:w-1/2">
          <.input
            id="place_manual_latitude"
            name="place_manual[latitude]"
            type="number"
            label={gettext("Latitude")}
            value={@changeset.changes[:latitude] || ""}
            step="any"
            readonly={not @can_edit_coords}
            errors={
              if @changeset.action do
                @changeset.errors |> Keyword.get_values(:latitude) |> Enum.map(&elem(&1, 0))
              else
                []
              end
            }
          />
        </div>
        <div class="sm:w-1/2">
          <.input
            id="place_manual_longitude"
            name="place_manual[longitude]"
            type="number"
            label={gettext("Longitude")}
            value={@changeset.changes[:longitude] || ""}
            step="any"
            readonly={not @can_edit_coords}
            errors={
              if @changeset.action do
                @changeset.errors |> Keyword.get_values(:longitude) |> Enum.map(&elem(&1, 0))
              else
                []
              end
            }
          />
        </div>
      </div>
    </div>
    """
  end

  # Where a person who can't add places goes when the search finds nothing.
  defp places_fallback(assigns) do
    ~H"""
    <span id="places-fallback">
      <.sentence text={
        gettext("Find the place in %{places} and check in from its page.", places: "%{places}")
      }>
        <:part name="places">
          <.link href={~p"/places"} class="link">{gettext("Places")}</.link>
        </:part>
      </.sentence>
    </span>
    """
  end

  # Identify the place without creating it or resolving an OpenStreetMap result.
  defp place_source(
         %{assigns: %{place_mode: :selected, selected_place: %{source: _} = result}},
         _
       ),
       do: {:ok, {:selected, result}}

  defp place_source(%{assigns: %{place_mode: :none, place_loading: true}}, _),
    do: {:error, :search_loading}

  defp place_source(%{assigns: %{current_scope: scope, place_mode: mode}}, params)
       when mode == :manual or (mode == :none and map_size(params) > 0) do
    scope |> Scope.contributor?() |> manual_source(params)
  end

  defp place_source(_socket, _params), do: {:error, :no_place_selected}

  defp manual_source(true, params), do: {:ok, {:manual, params}}
  defp manual_source(false, _params), do: {:error, :unauthorized}

  defp validate_place_source({:selected, _result}), do: :ok

  defp validate_place_source({:manual, params}),
    do: params |> Places.change_new_place() |> checked_place()

  defp checked_place(%Ecto.Changeset{valid?: true}), do: :ok
  defp checked_place(changeset), do: {:error, changeset}

  defp resolve_place(socket, params), do: socket |> place_source(params) |> resolve_source()

  defp resolve_source({:ok, {:selected, result}}), do: PlaceLookup.resolve(result)

  defp resolve_source({:ok, {:manual, manual_params}}) do
    Places.create_local_place(
      manual_params,
      &CanonicalRoutes.place_uri/1,
      &CanonicalRoutes.place_url/1
    )
  end

  defp resolve_source({:error, _reason} = error), do: error

  defp to_float(val) when is_float(val), do: val
  defp to_float(val) when is_integer(val), do: val * 1.0

  defp to_float(val) when is_binary(val) do
    case Float.parse(val) do
      {f, ""} -> f
      _ -> 0.0
    end
  end

  defp parse_index(value) do
    case Integer.parse(value) do
      {index, ""} when index >= 0 -> {:ok, index}
      _ -> :error
    end
  end
end
