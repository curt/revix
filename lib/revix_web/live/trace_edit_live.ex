defmodule RevixWeb.TraceEditLive do
  @moduledoc """
  Edits a trace: its name and time zone, deleting it, renaming and deleting
  waypoints, and linking waypoints to places, either an existing place nearby
  or a new one created from OpenStreetMap.
  Only the trace's author, while a contributor or owner, may use it. The
  context functions check that again on every change.
  """
  use RevixWeb, :live_view

  require Logger

  alias Revix.Places
  alias Revix.Traces
  alias Revix.Traces.{Trace, Waypoint}
  alias RevixWeb.Live.PlaceLookup
  alias RevixWeb.Live.TagForm

  # Waypoints are snapped to the trace, so search close around them.
  @search_accuracy 50.0

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    id
    |> Traces.get_trace()
    |> mount_trace(socket)
  end

  defp mount_trace({:error, :not_found}, socket),
    do:
      {:ok, socket |> put_flash(:error, gettext("Trace not found.")) |> redirect(to: ~p"/traces")}

  defp mount_trace({:ok, trace}, socket) do
    socket.assigns.current_scope
    |> Traces.can_edit?(trace)
    |> mount_editable(trace, socket)
  end

  defp mount_editable(false, trace, socket) do
    {:ok,
     socket
     |> put_flash(:error, gettext("You are not allowed to edit this trace."))
     |> redirect(to: ~p"/traces/#{trace.id}")}
  end

  defp mount_editable(true, trace, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Edit %{name}", name: trace.name))
     |> assign(:trace, trace)
     |> assign_form(Trace.update_changeset(trace, %{}))
     |> assign(:timezones, Tzdata.zone_list() |> Enum.sort())
     |> assign(:pending_delete, false)
     |> assign(:pending_waypoint, nil)
     |> clear_rename()
     |> clear_lookup()
     |> TagForm.attach_tags({:saved, :trace})}
  end

  @impl true
  def handle_event("validate", %{"trace" => params}, socket) do
    changeset =
      socket.assigns.trace
      |> Trace.update_changeset(Map.take(params, ["name", "starts_tz"]))
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"trace" => params}, socket) do
    socket.assigns.current_scope
    |> Traces.update_trace(socket.assigns.trace, Map.take(params, ["name", "starts_tz"]))
    |> after_save(socket)
  end

  def handle_event("find_place", %{"id" => id}, socket) do
    socket.assigns.trace
    |> find_waypoint(id)
    |> start_lookup(socket)
  end

  def handle_event("select_place", %{"index" => index}, socket) do
    with %Waypoint{} = waypoint <- socket.assigns.lookup_waypoint,
         {index, ""} <- Integer.parse(index),
         %{} = result <- Enum.at(socket.assigns.place_results, index),
         {:ok, place} <- PlaceLookup.resolve(result),
         {:ok, _} <- Traces.link_waypoint_place(socket.assigns.current_scope, waypoint, place) do
      {:noreply, socket |> reload_trace() |> clear_lookup()}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Could not link that place."))}
    end
  end

  def handle_event("close_lookup", _params, socket), do: {:noreply, clear_lookup(socket)}

  def handle_event("unlink_place", %{"id" => id}, socket) do
    socket.assigns.trace
    |> find_waypoint(id)
    |> unlink(socket)
  end

  def handle_event("request_delete", _params, socket),
    do: {:noreply, assign(socket, :pending_delete, true)}

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign(socket, :pending_delete, false)}

  def handle_event("confirm_delete", _params, socket) do
    socket.assigns.current_scope
    |> Traces.delete_trace(socket.assigns.trace)
    |> after_delete(socket)
  end

  def handle_event("edit_waypoint_name", %{"id" => id}, socket) do
    socket.assigns.trace
    |> find_waypoint(id)
    |> start_rename(socket)
  end

  def handle_event("cancel_waypoint_name", _params, socket),
    do: {:noreply, clear_rename(socket)}

  def handle_event("rename_waypoint", %{"waypoint" => %{"name" => name}}, socket),
    do: rename_waypoint(socket.assigns.renaming_waypoint, name, socket)

  def handle_event("request_delete_waypoint", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :pending_waypoint, find_waypoint(socket.assigns.trace, id))}

  def handle_event("cancel_delete_waypoint", _params, socket),
    do: {:noreply, assign(socket, :pending_waypoint, nil)}

  def handle_event("confirm_delete_waypoint", _params, socket),
    do: delete_waypoint(socket.assigns.pending_waypoint, socket)

  @impl true
  def handle_info({ref, {:osm_results, result, db_results}}, socket) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, osm_results(socket, ref == socket.assigns.lookup_ref, result, db_results)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, socket) do
    Logger.warning("Trace waypoint place search crashed: #{inspect(reason)}")
    {:noreply, osm_failed(socket, ref == socket.assigns.lookup_ref)}
  end

  defp after_save({:ok, trace}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, gettext("Trace saved."))
     |> reload_trace()
     |> assign_form(Trace.update_changeset(trace, %{}))}
  end

  defp after_save({:error, %Ecto.Changeset{} = changeset}, socket),
    do: {:noreply, assign_form(socket, Map.put(changeset, :action, :update))}

  # The author was checked at mount, so deleting succeeds or raises.
  defp after_delete({:ok, _trace}, socket),
    do:
      {:noreply,
       socket |> put_flash(:info, gettext("Trace deleted.")) |> redirect(to: ~p"/traces")}

  defp start_rename(nil, socket), do: {:noreply, socket}

  defp start_rename(waypoint, socket) do
    {:noreply,
     assign(socket,
       renaming_waypoint: waypoint,
       name_form: waypoint |> Waypoint.name_changeset(%{}) |> to_form(as: :waypoint)
     )}
  end

  defp rename_waypoint(nil, _name, socket), do: {:noreply, socket}

  defp rename_waypoint(waypoint, name, socket) do
    socket.assigns.current_scope
    |> Traces.rename_waypoint(waypoint, name)
    |> after_rename(socket)
  end

  defp after_rename({:ok, _waypoint}, socket),
    do:
      {:noreply,
       socket
       |> put_flash(:info, gettext("Waypoint renamed."))
       |> reload_trace()
       |> clear_rename()}

  defp after_rename({:error, %Ecto.Changeset{} = changeset}, socket) do
    form = changeset |> Map.put(:action, :update) |> to_form(as: :waypoint)
    {:noreply, assign(socket, :name_form, form)}
  end

  defp after_rename({:error, reason}, socket) do
    Logger.warning("Could not rename trace waypoint: #{inspect(reason)}")

    {:noreply,
     socket |> put_flash(:error, gettext("Could not rename that waypoint.")) |> clear_rename()}
  end

  defp clear_rename(socket), do: assign(socket, renaming_waypoint: nil, name_form: nil)

  defp delete_waypoint(nil, socket), do: {:noreply, socket}

  defp delete_waypoint(waypoint, socket) do
    socket.assigns.current_scope
    |> Traces.delete_waypoint(waypoint)
    |> after_delete_waypoint(assign(socket, :pending_waypoint, nil))
  end

  defp after_delete_waypoint({:ok, _waypoint}, socket),
    do: {:noreply, socket |> put_flash(:info, gettext("Waypoint deleted.")) |> reload_trace()}

  defp after_delete_waypoint({:error, reason}, socket) do
    Logger.warning("Could not delete trace waypoint: #{inspect(reason)}")
    {:noreply, put_flash(socket, :error, gettext("Could not delete that waypoint."))}
  end

  # Only waypoints of the trace being edited, whatever id the client sends.
  defp find_waypoint(trace, id), do: Enum.find(trace.waypoints, &(&1.id == id))

  defp start_lookup(nil, socket), do: {:noreply, socket}

  defp start_lookup(waypoint, socket) do
    {lat, lon} = Waypoint.lat_lon(waypoint)
    db_results = Places.search_nearby_db(lat, lon, @search_accuracy)

    task =
      Task.async(fn ->
        {:osm_results, Places.search_nearby_osm(lat, lon, @search_accuracy), db_results}
      end)

    {:noreply,
     assign(socket,
       lookup_waypoint: waypoint,
       lookup_ref: task.ref,
       place_results: db_results,
       place_loading: true,
       place_search_error: nil
     )}
  end

  defp osm_results(socket, false, _result, _db_results), do: socket

  defp osm_results(socket, true, {:ok, osm_results}, db_results) do
    assign(socket,
      place_results: Places.merge_place_results(db_results, osm_results),
      place_loading: false,
      lookup_ref: nil
    )
  end

  defp osm_results(socket, true, {:error, :osm_unavailable}, _db_results) do
    assign(socket,
      place_loading: false,
      lookup_ref: nil,
      place_search_error:
        gettext("OpenStreetMap couldn't be reached, so only places already here are listed.")
    )
  end

  defp osm_failed(socket, false), do: socket
  defp osm_failed(socket, true), do: osm_results(socket, true, {:error, :osm_unavailable}, [])

  defp unlink(nil, socket), do: {:noreply, socket}

  defp unlink(waypoint, socket) do
    {:ok, _} = Traces.unlink_waypoint_place(socket.assigns.current_scope, waypoint)
    {:noreply, reload_trace(socket)}
  end

  # Saving doesn't leave the page, so the UnsavedChanges hook reads
  # `pending_edits` instead of counting keystrokes. Params, not changes: a
  # blanked name fails validation and drops out of the changes.
  defp assign_form(socket, %{params: params, data: trace} = changeset) do
    pending =
      Enum.any?([name: "name", starts_tz: "starts_tz"], fn {field, key} ->
        Map.has_key?(params, key) and params[key] != Map.get(trace, field)
      end)

    assign(socket, form: to_form(changeset), pending_edits: pending)
  end

  defp reload_trace(socket) do
    {:ok, trace} = Traces.get_trace(socket.assigns.trace.id)
    assign(socket, :trace, trace)
  end

  defp clear_lookup(socket) do
    assign(socket,
      lookup_waypoint: nil,
      lookup_ref: nil,
      place_results: [],
      place_loading: false,
      place_search_error: nil
    )
  end
end
