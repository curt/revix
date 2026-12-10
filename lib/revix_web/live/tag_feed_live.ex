defmodule RevixWeb.TagFeedLive do
  @moduledoc "The tag page for signed-in people: its entries load as they scroll."
  use RevixWeb, :live_view

  import RevixWeb.TagPage, only: [tag_page: 1]

  alias Revix.ActivityFeed
  alias Revix.Tags
  alias RevixWeb.Live.ActivityFeedHelpers, as: Helpers
  alias RevixWeb.TagPage

  on_mount RevixWeb.Live.Locale
  on_mount {RevixWeb.Live.PersonAuth, :require_authenticated_person}

  @impl true
  def mount(_params, %{"tag_id" => tag_id}, socket) do
    tag_id
    |> Tags.get_tag()
    |> mount_tag(socket)
  end

  defp mount_tag({:error, :not_found}, socket), do: {:ok, push_navigate(socket, to: ~p"/")}

  defp mount_tag({:ok, tag}, socket) do
    limit = Application.get_env(:revix, :home)[:activity_limit] || 50

    {activities, has_more} =
      ActivityFeed.build_tag_activities(tag, socket.assigns.current_scope, nil, limit)

    {:ok,
     socket
     |> assign(TagPage.page_assigns(tag, socket.assigns.current_scope))
     |> assign(
       page_title: TagPage.page_title(tag, socket.assigns.site),
       activities: activities,
       limit: limit,
       cursor: Helpers.next_cursor(activities, nil),
       has_more: has_more
     )}
  end

  @impl true
  def handle_event("load_more", _params, socket) do
    %{tag: tag, activities: activities, cursor: cursor, limit: page_size} = socket.assigns

    {new_activities, has_more} =
      ActivityFeed.build_tag_activities(tag, socket.assigns.current_scope, cursor, page_size)

    {:noreply,
     assign(socket,
       activities: activities ++ new_activities,
       cursor: Helpers.next_cursor(new_activities, cursor),
       has_more: has_more
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      site={@site}
      current_path={@current_path}
    >
      <.tag_page
        tag={@tag}
        can_edit={@can_edit}
        activities={@activities}
        has_more={@has_more}
        traces={@traces}
        places={@places}
        others={@others}
        map_traces={@map_traces}
        show_map={@show_map}
      />
    </Layouts.app>
    """
  end
end
