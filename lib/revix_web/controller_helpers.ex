defmodule RevixWeb.Controller.Helpers do
  @moduledoc """
  Responses shared by controllers: page titles, ActivityPub and GeoJSON
  bodies, tombstones, social meta, and image re-transform redirects.
  """

  use RevixWeb, :verified_routes
  use Gettext, backend: RevixWeb.Gettext

  alias RevixWeb.Locale

  @doc "A page's `<title>`: its own name, then the site's."
  def page_title(nil, site_title), do: site_title

  def page_title(title, site_title),
    do: gettext("%{title} · %{site}", title: title, site: site_title)

  @doc """
  Plug assigning `:page_title` from a `gettext_noop` title, translated at
  request time.
  """
  def put_page_title(conn, title) do
    Plug.Conn.assign(
      conn,
      :page_title,
      page_title(Gettext.gettext(RevixWeb.Gettext, title), conn.assigns.site.title)
    )
  end

  def activity(conn, data, opts \\ []) do
    conn
    |> Plug.Conn.put_resp_content_type("application/activity+json")
    |> Plug.Conn.put_status(Keyword.get(opts, :status, 200))
    |> Phoenix.Controller.json(Revix.ActivityPub.contextify(data))
  end

  def geo(conn, data) do
    conn
    |> Plug.Conn.put_resp_content_type("application/geo+json")
    |> Phoenix.Controller.json(
      Geo.JSON.encode!(%Geo.GeometryCollection{geometries: data}, feature: true)
    )
  end

  @doc """
  Assigns a page's Open Graph tags and the Twitter card built from them.
  """
  def assign_social_meta(conn, og) do
    conn
    |> Plug.Conn.assign(:head_meta, og)
    |> Plug.Conn.assign(:twitter_meta, RevixWeb.StructuredData.twitter_card(og))
  end

  @doc """
  The response for a deleted (tombstoned) entry: an ActivityStreams Tombstone
  with 410 for ActivityPub clients, and `{:error, :tombstoned}` (also 410, via
  the fallback controller) for every other format.
  """
  def tombstoned(conn, entry, "activity"),
    do: activity(conn, Revix.ActivityPub.to_tombstone_activity(entry), status: 410)

  def tombstoned(_conn, _entry, _format), do: {:error, :tombstoned}

  @doc """
  Re-runs image transforms for a checkin or post looked up by the caller, and
  redirects with a flash saying how it went.
  """
  def retransform_entry_images(conn, {:ok, %{tombstoned_at: ts}}, kind) when not is_nil(ts) do
    conn
    |> Phoenix.Controller.put_flash(:error, deleted_message(kind))
    |> Phoenix.Controller.redirect(to: entry_index_path(kind))
  end

  def retransform_entry_images(conn, {:ok, entry}, kind) do
    Revix.Media.retransform_images_for_entry(entry.id)

    conn
    |> Phoenix.Controller.put_flash(:info, gettext("Photos re-transformed."))
    |> Phoenix.Controller.redirect(to: entry_show_path(kind, entry.id))
  end

  def retransform_entry_images(conn, {:error, _reason}, kind) do
    conn
    |> Phoenix.Controller.put_flash(:error, not_found_message(kind))
    |> Phoenix.Controller.redirect(to: entry_index_path(kind))
  end

  defp deleted_message(:checkin), do: gettext("Check-in has been deleted.")
  defp deleted_message(:post), do: gettext("Post has been deleted.")

  defp not_found_message(:checkin), do: gettext("Check-in not found.")
  defp not_found_message(:post), do: gettext("Post not found.")

  defp entry_index_path(:checkin), do: Locale.localize_path(~p"/checkins")
  defp entry_index_path(:post), do: Locale.localize_path(~p"/posts")

  defp entry_show_path(:checkin, id), do: Locale.localize_path(~p"/checkins/#{id}")
  defp entry_show_path(:post, id), do: Locale.localize_path(~p"/posts/#{id}")
end
