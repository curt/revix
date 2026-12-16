defmodule RevixWeb.FeedResponse do
  @moduledoc """
  The Atom or RSS response every feed controller sends: site, person and tag.
  """
  import Phoenix.Controller, only: [put_format: 2, put_view: 2, render: 3]
  import Plug.Conn, only: [put_resp_content_type: 2]

  alias RevixWeb.FeedActivity

  @doc "A feed's own assigns; its `id` is its URL."
  def meta(title, subtitle, feed_url, alternate_url) do
    %{
      feed_title: title,
      feed_subtitle: subtitle,
      feed_id: feed_url,
      feed_self_url: feed_url,
      feed_alternate_url: alternate_url
    }
  end

  @doc "Renders `activities` as an Atom or RSS feed with `meta/4`'s assigns."
  def render(conn, format, activities, meta) do
    updated_at = feed_updated_at(activities)

    conn
    |> put_format(to_string(format))
    |> put_view(feed_view(format))
    |> put_resp_content_type(content_type(format))
    |> render(:index, Map.merge(meta, %{activities: activities, updated_at: updated_at}))
  end

  defp feed_view(:atom), do: RevixWeb.FeedATOM
  defp feed_view(:rss), do: RevixWeb.FeedRSS

  defp content_type(:atom), do: "application/atom+xml"
  defp content_type(:rss), do: "application/rss+xml"

  defp feed_updated_at(activities) do
    activities
    |> Enum.map(fn {_, item} -> FeedActivity.effective_updated(item) end)
    |> Enum.max(DateTime, fn -> DateTime.utc_now() end)
  end
end
