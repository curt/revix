defmodule RevixWeb.TagController do
  use RevixWeb, :controller

  alias Phoenix.LiveView.Controller
  alias Revix.ActivityFeed
  alias Revix.Tags
  alias RevixWeb.Live.Locale, as: LiveLocale
  alias RevixWeb.TagPage

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, tag} <- Tags.get_tag(id) do
      show_by_format(conn, tag, get_format(conn))
    end
  end

  defp show_by_format(conn, tag, "geo"),
    do: geo(conn, TagPage.geo_features(tag, conn.assigns.current_scope))

  defp show_by_format(conn, tag, _format) do
    tag
    |> tag_path()
    |> show_canonical(conn, tag)
  end

  defp show_canonical(path, %{request_path: path} = conn, tag) do
    conn
    |> assign(:head_links, TagPage.head_links(tag))
    |> assign(:page_title, TagPage.page_title(tag, conn.assigns.site))
    |> assign(
      :meta_description,
      gettext("Everything tagged “%{tag}” on %{site}.",
        tag: tag.name,
        site: conn.assigns.site.title
      )
    )
    |> render_page(tag, conn.assigns.current_scope)
  end

  defp show_canonical(path, conn, _tag), do: conn |> put_status(301) |> redirect(to: path)

  # Signed-in people get the live page, which loads more as they scroll.
  defp render_page(conn, tag, nil) do
    limit = Application.get_env(:revix, :home)[:activity_limit] || 50

    render(
      conn,
      :show,
      Map.put(
        TagPage.page_assigns(tag, nil),
        :activities,
        ActivityFeed.build_tag_activities(tag, nil, limit)
      )
    )
  end

  defp render_page(conn, tag, _scope),
    do:
      Controller.live_render(conn, RevixWeb.TagFeedLive,
        session: Map.put(LiveLocale.session(conn), "tag_id", tag.id)
      )
end
