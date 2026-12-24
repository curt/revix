defmodule RevixWeb.EntryLikeLive do
  use RevixWeb, :live_view

  on_mount RevixWeb.Live.Locale

  alias Revix.Entries
  alias Revix.Likes
  alias Revix.People.Scope
  alias RevixWeb.Live.BrowserTimezone
  alias RevixWeb.Live.PersonAuth

  @impl true
  def mount(_params, session, socket) do
    session["entry_uri"]
    |> Entries.get_entry_by_uri()
    |> mount_for_entry(session, socket)
  end

  # The entry can be deleted between the page render and the socket connecting;
  # render nothing rather than crash.
  defp mount_for_entry({:error, :not_found}, _session, socket) do
    {:ok, assign(socket, :entry_found, false)}
  end

  defp mount_for_entry({:ok, entry}, session, socket) do
    entry_uri = entry.uri
    entry_author_uri = session["entry_author_uri"]
    scope = PersonAuth.scope_from_session(session)

    if connected?(socket) do
      Entries.subscribe_to_context(entry.context)
    end

    likes = Likes.get_active_likes_for_entry(entry_uri)

    socket =
      socket
      |> assign(:entry_found, true)
      |> assign(:entry_uri, entry_uri)
      |> assign(:entry_context_uri, entry.context)
      |> assign(:entry_author_uri, entry_author_uri)
      |> assign(:current_scope, scope)
      |> assign(:owner?, Scope.owner?(scope))
      |> assign(:like_error, nil)
      |> assign(:show_all_likers, false)
      |> assign(:likers_closed, false)
      |> assign(:timezone, BrowserTimezone.from_connect_params(socket))
      |> assign_like_state(likes, scope, entry_author_uri)

    {:ok, socket}
  end

  @impl true
  def handle_event("like", _params, socket) do
    scope = socket.assigns.current_scope
    entry_uri = socket.assigns.entry_uri
    context_uri = socket.assigns.entry_context_uri
    tz = socket.assigns.timezone

    case Likes.like_entry(scope, entry_uri, tz, context_uri) do
      {:ok, _} -> {:noreply, assign(socket, :like_error, nil)}
      {:error, :self_like} -> {:noreply, socket}
      # Shown inline: this LiveView is nested in a page whose flash it can't reach.
      {:error, _} -> {:noreply, assign(socket, :like_error, gettext("Could not like entry."))}
    end
  end

  @impl true
  def handle_event("unlike", _params, socket) do
    scope = socket.assigns.current_scope
    entry_uri = socket.assigns.entry_uri
    context_uri = socket.assigns.entry_context_uri

    case Likes.unlike_entry(scope, entry_uri, context_uri) do
      {:ok, _} -> {:noreply, socket}
      {:error, _} -> {:noreply, socket}
    end
  end

  # Opens the full liker list, with Block buttons, for the owner only.
  def handle_event("show_all_likers", _params, socket) do
    {:noreply, assign(socket, :show_all_likers, socket.assigns.owner?)}
  end

  def handle_event("hide_all_likers", _params, socket) do
    {:noreply, assign(socket, show_all_likers: false, likers_closed: true)}
  end

  @impl true
  def handle_info({:entry_liked, entry_uri, _liker_uri}, socket)
      when entry_uri == socket.assigns.entry_uri do
    {:noreply, reload_likes(socket)}
  end

  @impl true
  def handle_info({:entry_unliked, entry_uri, _liker_uri}, socket)
      when entry_uri == socket.assigns.entry_uri do
    {:noreply, reload_likes(socket)}
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

  defp reload_likes(socket) do
    likes = Likes.get_active_likes_for_entry(socket.assigns.entry_uri)

    assign_like_state(
      socket,
      likes,
      socket.assigns.current_scope,
      socket.assigns.entry_author_uri
    )
  end

  defp viewer_uri(%Scope{person: %{uri: uri}}), do: uri
  defp viewer_uri(nil), do: nil

  defp assign_like_state(socket, likes, scope, entry_author_uri) do
    person_uri = viewer_uri(scope)
    liked = person_uri && Enum.any?(likes, &(&1.author_uri == person_uri))
    can_like = not is_nil(person_uri) and person_uri != entry_author_uri

    socket
    |> assign(:likes, likes)
    |> assign(:liked, liked)
    |> assign(:can_like, can_like)
  end

  defp like_label(true), do: gettext("Unlike")
  defp like_label(false), do: gettext("Like")
end
