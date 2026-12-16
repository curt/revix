defmodule RevixWeb.CheckinEditLive do
  use RevixWeb, :live_view

  alias RevixWeb.Live.EntryForm
  alias RevixWeb.Live.TagForm
  alias RevixWeb.Locale

  alias Revix.People.Scope

  import RevixWeb.Live.EntryHelpers

  alias Revix.Entries
  alias Revix.EntryPeople
  alias Revix.Media

  @editable_fields [:content, :starts_at_local, :starts_tz]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    case Entries.get_local_checkin(id, scope) do
      {:ok, checkin} ->
        cond do
          checkin.author_uri != scope.person.uri ->
            {:ok,
             socket
             |> put_flash(:error, gettext("You are not authorized to edit this check-in."))
             |> redirect(to: ~p"/checkins")}

          not is_nil(checkin.tombstoned_at) ->
            {:ok,
             socket
             |> put_flash(:error, gettext("This check-in has been deleted."))
             |> redirect(to: ~p"/checkins")}

          true ->
            companions =
              EntryPeople.get_companions_for_entry(checkin.uri)
              |> Enum.filter(& &1.person)
              |> Enum.map(&normalize_person(&1.person))

            image_captions = build_image_captions(checkin.entry_images)

            socket =
              socket
              |> assign(:checkin, checkin)
              |> assign(
                :page_title,
                gettext("Edit check-in at %{place}", place: checkin.place.name)
              )
              |> assign(:checkin_published, not is_nil(checkin.published_at_utc))
              |> assign(:can_edit_datetime, Scope.owner?(scope))
              |> assign(:timezones, Tzdata.zone_list() |> Enum.sort())
              |> assign(:visibility_options, visibility_options())
              |> assign(
                :form,
                Entries.change_checkin_for_update(checkin, scope.role) |> to_form(as: :checkin)
              )
              |> assign(:companions, companions)
              |> assign(:companion_query, "")
              |> assign(:companion_results, [])
              |> assign(:image_captions, image_captions)
              |> assign(:original_image_captions, image_captions)
              |> assign(:pending_edits, false)
              |> assign(:upload_captions, %{})
              |> assign(:upload_order, [])
              |> assign(:existing_image_order, [])
              |> assign(:pending_remove_image_id, nil)
              |> assign(:show_publish_modal, false)
              |> EntryForm.attach_companions({:saved, :checkin})
              |> TagForm.attach_tags({:saved, :checkin})
              |> EntryForm.attach_photos({:edit, &track_pending_edits/1})
              |> EntryForm.attach_dialogs()
              |> assign(:pending_publish_params, nil)
              |> assign(:pending_delete, false)
              |> allow_upload(:images,
                accept: ~w(.jpg .jpeg .gif .png .webp),
                max_entries: 10,
                max_file_size: 20_000_000
              )

            {:ok, socket}
        end

      {:error, :not_found} ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Check-in not found."))
         |> redirect(to: ~p"/checkins")}
    end
  end

  @impl true
  def handle_event("confirm_remove_image", _params, socket) do
    image_id = socket.assigns.pending_remove_image_id
    checkin = socket.assigns.checkin
    scope = socket.assigns.current_scope

    if image_id do
      Media.remove_image_from_entry(checkin.id, image_id)
      Entries.update_local_checkin(checkin, %{}, scope.role)
    end

    captions = Map.delete(socket.assigns.image_captions, image_id)
    original_captions = Map.delete(socket.assigns.original_image_captions, image_id)
    order = List.delete(socket.assigns.existing_image_order, image_id)
    {:ok, updated_checkin} = Entries.get_local_checkin(checkin.id, scope)

    {:noreply,
     socket
     |> assign(:checkin, updated_checkin)
     |> assign(:pending_remove_image_id, nil)
     |> assign(:image_captions, captions)
     |> assign(:original_image_captions, original_captions)
     |> assign(:existing_image_order, order)
     |> track_pending_edits()}
  end

  def handle_event(
        "update_caption",
        %{"_target" => [_, key], "photo_caption" => captions_map},
        socket
      ) do
    {:noreply,
     socket
     |> EntryForm.update_photo_field(key, :caption, Map.get(captions_map, key, ""))
     |> track_pending_edits()}
  end

  def handle_event("validate", %{"checkin" => checkin_params}, socket) do
    role = socket.assigns.current_scope.role

    form =
      socket.assigns.checkin
      |> Entries.change_checkin_for_update(checkin_params, role)
      |> Map.put(:action, :validate)
      |> to_form(as: :checkin)

    {:noreply, socket |> assign(:form, form) |> track_pending_edits()}
  end

  def handle_event(
        "submit",
        %{"checkin" => checkin_params, "action" => "publish"},
        socket
      ) do
    {:noreply,
     socket
     |> assign(:show_publish_modal, true)
     |> assign(:pending_publish_params, checkin_params)}
  end

  def handle_event("submit", %{"checkin" => checkin_params, "action" => "view"}, socket) do
    do_update_checkin(socket, checkin_params, :view)
  end

  def handle_event("submit", %{"checkin" => checkin_params}, socket) do
    do_update_checkin(socket, checkin_params, :draft)
  end

  def handle_event("view", _params, %{assigns: %{pending_edits: true}} = socket) do
    {:noreply, put_flash(socket, :error, gettext("Save or discard your changes first."))}
  end

  def handle_event("view", _params, socket) do
    {:noreply, redirect(socket, to: checkin_path(socket.assigns.checkin))}
  end

  def handle_event("confirm_publish", _params, socket) do
    scope = socket.assigns.current_scope
    checkin = socket.assigns.checkin
    checkin_params = socket.assigns.pending_publish_params

    do_update_and_save_images(socket)

    case Entries.update_local_checkin(checkin, checkin_params, scope.role,
           enqueue_delivery: false
         ) do
      {:ok, updated} ->
        next_position = length(checkin.entry_images)
        consume_uploads(socket, updated.id, scope.person.uri, next_position)

        case Entries.publish_local_checkin(updated) do
          {:ok, published} ->
            {:noreply,
             socket
             |> put_flash(:info, gettext("Check-in published."))
             |> redirect(to: checkin_path(published))}

          {:error, changeset} ->
            {:noreply,
             socket
             |> assign(:show_publish_modal, false)
             |> assign(:form, changeset |> Map.put(:action, :update) |> to_form(as: :checkin))}
        end

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:show_publish_modal, false)
         |> assign(:form, changeset |> Map.put(:action, :update) |> to_form(as: :checkin))}
    end
  end

  def handle_event("confirm_delete", _params, %{assigns: %{checkin_published: true}} = socket) do
    checkin = socket.assigns.checkin
    person = socket.assigns.current_scope.person

    case Entries.tombstone_entry(checkin) do
      {:ok, _tombstoned} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Check-in deleted."))
         |> redirect(to: person_path(person))}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(:pending_delete, false)
         |> put_flash(:error, gettext("Could not delete check-in."))}
    end
  end

  def handle_event("confirm_delete", _params, socket) do
    checkin = socket.assigns.checkin
    person = socket.assigns.current_scope.person

    case Entries.delete_entry(checkin) do
      {:ok, _deleted} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Check-in deleted."))
         |> redirect(to: person_path(person))}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(:pending_delete, false)
         |> put_flash(:error, gettext("Could not delete check-in."))}
    end
  end

  defp do_update_checkin(socket, checkin_params, after_save) do
    scope = socket.assigns.current_scope
    checkin = socket.assigns.checkin

    do_update_and_save_images(socket)

    next_position = length(checkin.entry_images)

    case Entries.update_local_checkin(checkin, checkin_params, scope.role,
           enqueue_delivery: false
         ) do
      {:ok, updated} ->
        consume_uploads(socket, updated.id, scope.person.uri, next_position)
        if socket.assigns.checkin_published, do: Entries.enqueue_delivery(updated, "Update")

        flash =
          if socket.assigns.checkin_published,
            do: gettext("Check-in updated."),
            else: gettext("Draft saved.")

        {:noreply,
         socket
         |> put_flash(:info, flash)
         |> redirect(to: save_destination(socket.assigns.checkin_published, after_save, updated))}

      {:error, changeset} ->
        {:noreply,
         assign(socket, :form, changeset |> Map.put(:action, :update) |> to_form(as: :checkin))}
    end
  end

  defp save_destination(false, :draft, checkin),
    do: Locale.localize_path(~o"/checkins/#{checkin.id}/edit")

  defp save_destination(_published, _after_save, checkin),
    do: checkin_path(checkin)

  defp track_pending_edits(socket) do
    assign_pending_edits(socket, socket.assigns.checkin, @editable_fields)
  end

  defp do_update_and_save_images(socket) do
    checkin = socket.assigns.checkin

    socket.assigns.existing_image_order
    |> Enum.with_index()
    |> Enum.each(fn {image_id, pos} ->
      Media.update_entry_image_position(checkin.id, image_id, pos)
    end)

    Enum.each(socket.assigns.image_captions, fn {image_id, attrs} ->
      case Media.get_image(image_id) do
        {:ok, image} ->
          Media.update_image(image, %{
            caption: attrs[:caption] || attrs["caption"],
            alt: attrs[:alt] || attrs["alt"]
          })

        _ ->
          :ok
      end
    end)
  end

  defp build_image_captions(entry_images) do
    Map.new(entry_images, fn ei ->
      {ei.image.id, %{caption: ei.image.caption || "", alt: ei.image.alt || ""}}
    end)
  end
end
