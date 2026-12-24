defmodule RevixWeb.FollowingLive do
  use RevixWeb, :live_view

  alias Revix.{Follows, People}
  alias Revix.Workers.DeliverAcceptFollowWorker

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if connected?(socket) do
      Follows.subscribe_to_follows(scope.person.uri)
    end

    {:ok,
     socket
     |> assign(:page_title, gettext("Following"))
     |> assign_target("")
     |> assign(:target_error, nil)
     |> assign(:follow_loading, false)
     |> load_follows()}
  end

  # With no tab in the URL, pending follow requests open Followers, where
  # they can be accepted.
  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, assign(socket, :tab, parse_tab(params["tab"], socket.assigns.pending_followers))}
  end

  @impl true
  def handle_event("update_target", %{"target_uri" => value}, socket) do
    {:noreply, socket |> assign_target(value) |> assign(:target_error, nil)}
  end

  @impl true
  def handle_event("follow", _params, %{assigns: %{follow_loading: true}} = socket),
    do: {:noreply, socket}

  def handle_event("follow", %{"target_uri" => target_uri}, socket) do
    uri = String.trim(target_uri)

    {:noreply,
     socket
     |> assign_target(target_uri)
     |> assign(:target_error, nil)
     |> start_follow(uri, actor_uri?(uri))}
  end

  @impl true
  def handle_event("unfollow", %{"following_uri" => following_uri}, socket) do
    scope = socket.assigns.current_scope

    case Follows.unfollow(scope, following_uri) do
      {:ok, _follow} ->
        {:noreply, socket |> load_follows() |> put_flash(:info, gettext("Unfollowed."))}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, gettext("Follow not found."))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to unfollow."))}
    end
  end

  @impl true
  def handle_event("accept", %{"follow_id" => follow_id}, socket) do
    case Follows.accept_follow(follow_id) do
      {:ok, follow} ->
        %{"follow_id" => follow.id, "follow_uri" => follow.uri}
        |> DeliverAcceptFollowWorker.new()
        |> Oban.insert()

        {:noreply, socket |> load_follows() |> put_flash(:info, gettext("Follower accepted."))}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, gettext("Follow not found."))}
    end
  end

  @impl true
  def handle_info(:follows_updated, socket) do
    {:noreply, load_follows(socket)}
  end

  @impl true
  def handle_async(:follow, {:ok, {:ok, _follow}}, socket) do
    {:noreply,
     socket
     |> follow_done()
     |> assign_target("")
     |> load_follows()
     |> put_flash(:info, gettext("Follow request sent."))}
  end

  def handle_async(:follow, {:ok, {:error, :self_follow}}, socket) do
    {:noreply,
     socket |> follow_done() |> put_flash(:error, gettext("You cannot follow yourself."))}
  end

  def handle_async(:follow, {:ok, {:error, :blocked}}, socket) do
    {:noreply, socket |> follow_done() |> put_flash(:error, gettext("That account is blocked."))}
  end

  def handle_async(:follow, _result, socket) do
    {:noreply,
     socket |> follow_done() |> put_flash(:error, gettext("Failed to send follow request."))}
  end

  defp start_follow(socket, uri, true) do
    scope = socket.assigns.current_scope

    socket
    |> assign(:follow_loading, true)
    |> start_async(:follow, fn -> Follows.follow(scope, uri) end)
  end

  defp start_follow(socket, _uri, false) do
    assign(
      socket,
      :target_error,
      gettext("Enter an Actor URI like https://example.com/users/alice.")
    )
  end

  defp follow_done(socket), do: assign(socket, :follow_loading, false)

  defp assign_target(socket, value) do
    assign(socket, :follow_form, to_form(%{"target_uri" => value}))
  end

  defp actor_uri?(uri) do
    case URI.new(uri) do
      {:ok, %URI{scheme: "https", host: host}} when is_binary(host) and host != "" ->
        true

      # Development instances can have local actors whose canonical URI uses HTTP.
      {:ok, %URI{scheme: "http", host: host}} when is_binary(host) and host != "" ->
        match?({:ok, %{origin: :local}}, People.get_person_by_uri(uri))

      _ ->
        false
    end
  end

  defp load_follows(socket) do
    person_uri = socket.assigns.current_scope.person.uri
    following = Follows.get_following_for_person(person_uri)
    followers = Follows.get_followers_for_person(person_uri)
    pending = Follows.get_pending_followers_for_person(person_uri)

    all_uris =
      (Enum.map(following, & &1.following_uri) ++
         Enum.map(followers, & &1.follower_uri) ++
         Enum.map(pending, & &1.follower_uri))
      |> Enum.uniq()

    people = People.get_people_by_uris(all_uris)

    socket
    |> assign(:following, following)
    |> assign(:followers, followers)
    |> assign(:pending_followers, pending)
    |> assign(:people, people)
  end

  defp parse_tab("following", _pending), do: :following
  defp parse_tab("followers", _pending), do: :followers
  defp parse_tab(_tab, []), do: :following
  defp parse_tab(_tab, _pending), do: :followers

  defp followers_label(followers, []),
    do: gettext("Followers (%{count})", count: length(followers))

  defp followers_label(followers, pending) do
    ngettext(
      "Followers (%{followers}) · 1 request",
      "Followers (%{followers}) · %{count} requests",
      length(pending),
      followers: length(followers)
    )
  end

  attr :person, :map, default: nil
  attr :uri, :string, required: true

  defp person_link(%{person: nil} = assigns) do
    ~H"""
    <span class="font-mono text-xs text-zinc-400" title={@uri}>{@uri}</span>
    """
  end

  defp person_link(assigns) do
    ~H"""
    <a href={localized_url(@person.url)} class="flex items-center gap-2 min-w-0" title={@uri}>
      <div class="avatar shrink-0">
        <div class="w-6 rounded-full">
          <.avatar_image
            person={@person}
            alt={@person.display_name || @person.username || @person.id}
          />
        </div>
      </div>
      <span class="truncate text-sm">{@person.display_name || @person.username || @person.id}</span>
    </a>
    """
  end
end
