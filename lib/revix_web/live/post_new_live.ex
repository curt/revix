defmodule RevixWeb.PostNewLive do
  use RevixWeb, :live_view

  alias RevixWeb.Live.EntryForm
  alias RevixWeb.Live.TagForm
  alias RevixWeb.Locale

  import RevixWeb.Live.EntryHelpers

  alias Revix.Entries
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.PostPlaces

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, gettext("New post"))
      |> assign(:post_form, Entries.change_post() |> to_form(as: :post))
      |> assign(:companions, [])
      |> assign(:companion_query, "")
      |> assign(:companion_results, [])
      |> assign(:selected_places, [])
      |> assign(:place_query, "")
      |> assign(:place_results, [])
      |> assign(:timezones, Tzdata.zone_list() |> Enum.sort())
      |> assign(:visibility_options, visibility_options())
      |> assign(:upload_captions, %{})
      |> assign(:upload_order, [])
      |> assign(:show_publish_modal, false)
      |> EntryForm.attach_companions(:draft)
      |> TagForm.attach_tags(:draft)
      |> EntryForm.attach_photos(:new)
      |> EntryForm.attach_dialogs()
      |> EntryForm.attach_traces(:draft)
      |> assign(:pending_publish_params, nil)
      |> allow_upload(:images,
        accept: ~w(.jpg .jpeg .gif .png .webp),
        max_entries: 10,
        max_file_size: 20_000_000
      )

    {:ok, socket}
  end

  @impl true
  def handle_event("set_timezone", %{"timezone" => tz}, socket) do
    form =
      Entries.change_post(%{"published_tz" => tz})
      |> to_form(as: :post)

    {:noreply, assign(socket, :post_form, form)}
  end

  def handle_event("validate", params, socket) do
    post_form =
      Entries.change_post(params["post"] || %{})
      |> Map.put(:action, :validate)
      |> to_form(as: :post)

    {:noreply, assign(socket, :post_form, post_form)}
  end

  def handle_event("search_places", %{"place_query" => query}, socket),
    do: {:noreply, PostPlaces.search(socket, query)}

  def handle_event("add_place", %{"uri" => uri}, socket),
    do: {:noreply, socket |> add_place(PostPlaces.pick(socket, uri)) |> PostPlaces.clear_search()}

  def handle_event("remove_place", %{"uri" => uri}, socket) do
    selected = Enum.reject(socket.assigns.selected_places, &(&1.uri == uri))
    {:noreply, assign(socket, :selected_places, selected)}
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

  def handle_event("submit", %{"post" => post_params, "action" => "publish"}, socket) do
    {:noreply,
     socket
     |> assign(:show_publish_modal, true)
     |> assign(:pending_publish_params, post_params)}
  end

  def handle_event("submit", %{"post" => post_params, "action" => "view"}, socket) do
    do_create_post(socket, post_params, :view)
  end

  def handle_event("submit", %{"post" => post_params}, socket) do
    do_create_post(socket, post_params, :draft)
  end

  def handle_event("confirm_publish", _params, socket) do
    do_create_post(socket, socket.assigns.pending_publish_params, :publish)
  end

  defp do_create_post(socket, post_params, mode) do
    scope = socket.assigns.current_scope
    companion_uris = Enum.map(socket.assigns.companions, & &1.uri)
    place_uris = Enum.map(socket.assigns.selected_places, & &1.uri)

    case Entries.save_new_post(
           scope,
           post_params,
           &CanonicalRoutes.post_uri/1,
           &CanonicalRoutes.post_url/1,
           mode: entries_mode(mode),
           companion_uris: companion_uris,
           place_uris: place_uris,
           after_commit: &attach(socket, &1, post_params)
         ) do
      {:ok, post, socket} ->
        {:noreply,
         socket
         |> put_flash(:info, saved_flash(mode))
         |> redirect(to: save_destination(mode, post))}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:show_publish_modal, false)
         |> assign(post_form: Map.put(changeset, :action, :insert) |> to_form(as: :post))}
    end
  end

  # Returns the socket, which may carry a flash for unreadable traces.
  defp attach(socket, post, post_params) do
    consume_uploads(socket, post.id, socket.assigns.current_scope.person.uri)
    TagForm.save_tags(socket, post)
    EntryForm.save_traces(socket, post, post.published_tz || post_params["published_tz"])
  end

  defp saved_flash(:publish), do: gettext("Post published.")
  defp saved_flash(_mode), do: gettext("Draft saved.")

  defp save_destination(:draft, post), do: Locale.localize_path(~o"/posts/#{post.id}/edit")
  defp save_destination(_mode, post), do: post_path(post)

  # View saves a draft, then shows it.
  defp entries_mode(:view), do: :draft
  defp entries_mode(mode), do: mode

  defp add_place(socket, {:ok, place}),
    do: assign(socket, :selected_places, socket.assigns.selected_places ++ [place])

  defp add_place(socket, :error), do: socket
end
