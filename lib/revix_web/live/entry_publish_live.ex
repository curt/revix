defmodule RevixWeb.EntryPublishLive do
  @moduledoc """
  The Publish button and its confirmation on a draft's show page. Renders
  only for the draft's author.
  """
  use RevixWeb, :live_view

  on_mount RevixWeb.Live.Locale

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.People.Scope
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.BrowserTimezone
  alias RevixWeb.Live.PersonAuth
  alias RevixWeb.Locale

  @impl true
  def mount(_params, session, socket) do
    scope = PersonAuth.scope_from_session(session)

    {:ok,
     socket
     |> assign(:current_scope, scope)
     |> assign(:entry, own_draft(session["entry_id"], scope))
     |> assign(:timezone, BrowserTimezone.from_connect_params(socket))
     |> assign(:show_publish_modal, false)}
  end

  # nil unless `scope`'s person wrote the draft: anyone else learns nothing.
  defp own_draft(id, %Scope{person: %{uri: uri}} = scope) do
    with {:ok, %Entry{type: type}} <- Entries.get_entry(id),
         {:ok, %Entry{author_uri: ^uri, published_at_utc: nil} = entry} <- fetch(type, id, scope) do
      entry
    else
      _ -> nil
    end
  end

  defp own_draft(_id, _scope), do: nil

  defp fetch(:post, id, scope), do: Entries.get_local_post(id, scope)
  defp fetch(:checkin, id, scope), do: Entries.get_local_checkin(id, scope)
  defp fetch(_type, _id, _scope), do: {:error, :not_found}

  @impl true
  def handle_event(_event, _params, %{assigns: %{entry: nil}} = socket), do: {:noreply, socket}

  def handle_event("request_publish", _params, socket),
    do: {:noreply, assign(socket, :show_publish_modal, true)}

  def handle_event("cancel_publish", _params, socket),
    do: {:noreply, assign(socket, :show_publish_modal, false)}

  def handle_event("confirm_publish", _params, socket) do
    socket.assigns.entry
    |> publish(socket)
    |> published(socket)
  end

  # Draft posts hold no zone: they take the browser's.
  defp publish(%Entry{type: :post} = post, socket) do
    %{timezone: tz, current_scope: scope} = socket.assigns

    Entries.publish_draft_post(
      post,
      %{"published_tz" => tz},
      scope.role,
      &CanonicalRoutes.post_url/1
    )
  end

  defp publish(%Entry{type: :checkin} = checkin, _socket),
    do: Entries.publish_draft_checkin(checkin)

  defp published({:ok, %Entry{type: :post} = post}, socket),
    do: done(socket, :info, gettext("Post published."), post_path(post))

  defp published({:ok, checkin}, socket),
    do: done(socket, :info, gettext("Check-in published."), checkin_path(checkin))

  defp published({:error, :not_found}, socket),
    do:
      done(
        socket,
        :error,
        gettext("This draft no longer exists."),
        index_path(socket.assigns.entry)
      )

  # The show page tells the author where it stands now.
  defp published({:error, _reason}, socket),
    do:
      done(
        socket,
        :error,
        gettext("This draft couldn't be published."),
        show_path(socket.assigns.entry)
      )

  defp done(socket, kind, message, to),
    do: {:noreply, socket |> put_flash(kind, message) |> redirect(to: to)}

  defp show_path(%Entry{type: :post} = post), do: post_path(post)
  defp show_path(checkin), do: checkin_path(checkin)

  defp index_path(%Entry{type: :post}), do: Locale.localize_path(~o"/posts")
  defp index_path(_checkin), do: Locale.localize_path(~o"/checkins")

  @impl true
  def render(%{entry: nil} = assigns), do: ~H""

  def render(assigns) do
    ~H"""
    <div>
      <button
        id="publish-entry"
        type="button"
        class="btn btn-primary p-2"
        phx-click="request_publish"
      >
        {gettext("Publish…")}
      </button>
      <.confirm_dialog
        id="publish-entry-modal"
        show={@show_publish_modal}
        title={confirm_title(@entry)}
        on_cancel="cancel_publish"
        on_confirm="confirm_publish"
        confirm_label={gettext("Publish")}
        return_focus="#publish-entry"
      >
        <p class="py-4">
          {gettext(
            "Publishing shares this with your followers. You can edit or delete it later, but you can't return it to draft."
          )}
        </p>
      </.confirm_dialog>
    </div>
    """
  end

  defp confirm_title(%Entry{type: :post}), do: gettext("Publish this post?")
  defp confirm_title(_checkin), do: gettext("Publish this check-in?")
end
