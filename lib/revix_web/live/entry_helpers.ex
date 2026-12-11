defmodule RevixWeb.Live.EntryHelpers do
  @moduledoc """
  Shared by entry form LiveViews: saving uploaded images, companion search,
  and pending edits.
  """

  use Gettext, backend: RevixWeb.Gettext

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [cancel_upload: 3]

  alias Revix.People
  alias RevixWeb.CanonicalRoutes

  defp media, do: Application.get_env(:revix, :media_impl, Revix.Media)

  def normalize_person(p) do
    %{
      uri: p.uri,
      display_name: p.display_name,
      username: p.username,
      avatar_url: CanonicalRoutes.avatar_url(p)
    }
  end

  @doc """
  Options for the visibility toggle, as `{label, value, icon}` triples.
  Values are the string forms of `Revix.Ecto.Visibility`.
  """
  def visibility_options do
    [
      {gettext("Public"), "public", "hero-globe-alt"},
      {gettext("Instance"), "instance", "hero-server"},
      {gettext("Followers"), "followers", "hero-user-group"},
      {gettext("Private"), "private", "hero-lock-closed"}
    ]
  end

  def search_companions("", _exclude_uri), do: []

  def search_companions(query, exclude_uri) do
    People.search_people(query, exclude_uri) |> Enum.map(&normalize_person/1)
  end

  def handle_cancel_upload(socket, ref) do
    captions = Map.delete(socket.assigns.upload_captions, ref)
    order = List.delete(socket.assigns.upload_order, ref)

    socket
    |> cancel_upload(:images, ref)
    |> assign(:upload_captions, captions)
    |> assign(:upload_order, order)
  end

  # Companions, places, and image removal save immediately, so only the form
  # fields, caption/alt edits, image order, and pending uploads are unsaved.
  def assign_pending_edits(socket, entry, fields) do
    %{form: form, uploads: uploads} = socket.assigns

    pending =
      form_edited?(form.source, fields) or
        Enum.any?(uploads.images.entries, &(not &1.cancelled?)) or
        socket.assigns.image_captions != socket.assigns.original_image_captions or
        images_reordered?(socket.assigns.existing_image_order, entry.entry_images)

    assign(socket, :pending_edits, pending)
  end

  defp form_edited?(changeset, fields) do
    changeset.changes
    |> Map.take(fields)
    |> Enum.any?(fn {field, value} ->
      normalize_line_endings(value) != normalize_line_endings(Map.get(changeset.data, field))
    end)
  end

  # Browsers submit textarea newlines as CRLF.
  defp normalize_line_endings(value) when is_binary(value),
    do: String.replace(value, "\r\n", "\n")

  defp normalize_line_endings(value), do: value

  defp images_reordered?([], _entry_images), do: false

  defp images_reordered?(order, entry_images),
    do: order != Enum.map(entry_images, & &1.image.id)

  # Saves and attaches the finished uploads. Options pick another upload than
  # `:images` and override the order and captions read from the assigns:
  # `upload:`, `order:`, `captions:`.
  def consume_uploads(socket, entry_id, author_uri, start_position \\ 0, opts \\ []) do
    upload = Keyword.get(opts, :upload, :images)
    upload_order = Keyword.get_lazy(opts, :order, fn -> socket.assigns.upload_order end)
    upload_captions = Keyword.get_lazy(opts, :captions, fn -> socket.assigns.upload_captions end)
    entries = socket.assigns.uploads[upload].entries

    position_map = build_position_map(entries, upload_order, start_position)

    Phoenix.LiveView.consume_uploaded_entries(socket, upload, fn %{path: temp_path}, entry ->
      position = Map.get(position_map, entry.ref, start_position)
      caption = get_in(upload_captions, [entry.ref, :caption])
      alt = get_in(upload_captions, [entry.ref, :alt])

      plug_upload = %Plug.Upload{
        path: temp_path,
        filename: entry.client_name,
        content_type: entry.client_type
      }

      %{
        file: plug_upload,
        author_uri: author_uri,
        content_type: entry.client_type,
        original_filename: entry.client_name
      }
      |> media().create_image()
      |> attach_uploaded_image(entry_id, position, image_meta(caption, alt))
    end)
  end

  defp attach_uploaded_image({:ok, image}, entry_id, position, meta) do
    media().attach_image_to_entry(entry_id, image.id, position)
    update_image_meta(image, meta)
    {:ok, image}
  end

  defp attach_uploaded_image(_error, _entry_id, _position, _meta), do: {:ok, :skipped}

  defp image_meta(caption, alt), do: %{} |> put_text(:caption, caption) |> put_text(:alt, alt)

  defp update_image_meta(_image, meta) when meta == %{}, do: :ok
  defp update_image_meta(image, meta), do: media().update_image(image, meta)

  defp put_text(map, _key, value) when value in [nil, false, ""], do: map
  defp put_text(map, key, value), do: Map.put(map, key, value)

  defp build_position_map(entries, [], start_position) do
    entries |> Enum.with_index(start_position) |> Map.new(fn {e, i} -> {e.ref, i} end)
  end

  defp build_position_map(entries, upload_order, start_position) do
    entries
    |> Enum.reduce({%{}, start_position + length(upload_order)}, fn entry, {map, fallback} ->
      case Enum.find_index(upload_order, &(&1 == entry.ref)) do
        nil -> {Map.put(map, entry.ref, fallback), fallback + 1}
        pos -> {Map.put(map, entry.ref, start_position + pos), fallback}
      end
    end)
    |> elem(0)
  end
end
