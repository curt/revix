defmodule RevixWeb.PersonFeedLive do
  use RevixWeb, :live_view

  alias Revix.ActivityFeed
  alias Revix.Entries
  alias Revix.Follows
  alias Revix.Likes
  alias Revix.People
  alias RevixWeb.Controller.Helpers, as: ControllerHelpers
  alias RevixWeb.Live.ActivityFeedHelpers, as: Helpers

  on_mount RevixWeb.Live.Locale
  on_mount {RevixWeb.Live.PersonAuth, :require_authenticated_person}

  @impl true
  def mount(_params, %{"person_id" => person_id}, socket) do
    case People.get_local_person(person_id) do
      {:ok, person} ->
        mount_for_person(socket, person)

      {:error, :not_found} ->
        {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  defp mount_for_person(socket, person) do
    scope = socket.assigns.current_scope
    limit = ActivityFeed.activity_limit()
    can_follow = scope.person.uri != person.uri and person.origin == :local

    if connected?(socket) do
      Entries.subscribe_to_feed()
      if can_follow, do: Follows.subscribe_to_follows(person.uri)
    end

    {activities, has_more} = ActivityFeed.build_person_activities(person, scope, nil, limit)

    {:ok,
     assign(socket,
       person: person,
       page_title: page_title(person, socket.assigns.site),
       activities: activities,
       limit: limit,
       cursor: Helpers.next_cursor(activities, nil),
       has_more: has_more,
       can_follow: can_follow,
       following?: can_follow and Follows.following?(scope.person.uri, person.uri)
     )}
  end

  defp page_title(person, site),
    do: ControllerHelpers.page_title(person.display_name || person.username, site.title)

  @impl true
  def handle_event("follow", _params, socket) do
    %{current_scope: scope, person: person} = socket.assigns

    case Follows.follow(scope, person.uri) do
      {:ok, _follow} ->
        {:noreply, assign(socket, :following?, true)}

      {:error, _reason} ->
        name = person.display_name || person.username || gettext("this person")
        {:noreply, put_flash(socket, :error, gettext("Could not follow %{name}.", name: name))}
    end
  end

  @impl true
  def handle_event("unfollow", _params, socket) do
    %{current_scope: scope, person: person} = socket.assigns

    # {:error, :not_found} (already unfollowed elsewhere) is not an error to the
    # viewer — the desired end state is "not following", which we now reflect.
    case Follows.unfollow(scope, person.uri) do
      {:error, %Ecto.Changeset{}} ->
        name = person.display_name || person.username || gettext("this person")
        {:noreply, put_flash(socket, :error, gettext("Could not unfollow %{name}.", name: name))}

      _ok_or_not_found ->
        {:noreply, assign(socket, :following?, false)}
    end
  end

  @impl true
  def handle_event("load_more", _params, socket) do
    %{
      current_scope: scope,
      person: person,
      activities: activities,
      cursor: cursor,
      limit: page_size
    } = socket.assigns

    {new_activities, has_more} =
      ActivityFeed.build_person_activities(person, scope, cursor, page_size)

    {:noreply,
     socket
     |> assign(:activities, activities ++ new_activities)
     |> assign(:cursor, Helpers.next_cursor(new_activities, cursor))
     |> assign(:has_more, has_more)}
  end

  @impl true
  def handle_info({:checkin_created, checkin}, socket) do
    with true <- checkin.author_uri == socket.assigns.person.uri,
         {:ok, full_checkin} <-
           Entries.get_local_checkin(checkin.id, socket.assigns.current_scope) do
      {:noreply, prepend_activity(socket, {:checkin, full_checkin})}
    else
      _hidden -> {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:post_created, post}, socket) do
    with true <- post.author_uri == socket.assigns.person.uri,
         {:ok, full_post} <- Entries.get_local_post(post.id, socket.assigns.current_scope) do
      {:noreply, prepend_activity(socket, {:post, full_post})}
    else
      _hidden -> {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:like_created, like}, socket) do
    scope = socket.assigns.current_scope

    with true <- like.author_uri == socket.assigns.person.uri,
         %{} = full_like <- Likes.get_like_with_object(like.id),
         true <- ActivityFeed.like_visible?(full_like, scope) do
      {:noreply, prepend_activity(socket, {:like, full_like})}
    else
      _ -> {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:note_created, comment}, socket) do
    scope = socket.assigns.current_scope

    with true <- comment.author_uri == socket.assigns.person.uri,
         {:ok, full_comment} <- Entries.Notes.get_note_for_feed(comment.id),
         true <- ActivityFeed.comment_visible?(full_comment, scope) do
      {:noreply, prepend_activity(socket, {:comment, full_comment})}
    else
      _ -> {:noreply, socket}
    end
  end

  @impl true
  def handle_info(:follows_updated, socket) do
    %{current_scope: scope, person: person} = socket.assigns
    {:noreply, assign(socket, :following?, Follows.following?(scope.person.uri, person.uri))}
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

  defp prepend_activity(socket, activity) do
    new_activities =
      [activity | socket.assigns.activities]
      |> ActivityFeed.group_activities()
      |> Enum.take(loaded_count(socket) + 1)

    assign(socket, :activities, new_activities)
  end

  defp loaded_count(socket), do: length(socket.assigns.activities)
end
