defmodule Revix.Entries.InlineImages do
  @moduledoc """
  Inline photo references in local entry content. Markdown such as
  `![Sunset](attachment:<image id>)` alone in its paragraph is stored as a bare
  `<img src="attachment:<id>" />` marker, which is swapped for the attached
  image when the content is shown.
  """

  alias Revix.Uploaders.Image

  @id "[1-9A-HJ-NP-Za-km-z]{11}"
  @marker ~r{<img src="attachment:(#{@id})" />}

  # Sanitized output: attribute values are escaped, so none holds a `"`.
  @ref ~S{<img\s[^>]*?src="attachment:[^"]*"[^>]*>}
  @gap ~S{(?:\s|<br />)*}
  @reference ~r{#{@ref}}
  # A paragraph or list item holding only references.
  @group "<(p|li)>(#{@gap}#{@ref}(?:#{@gap}#{@ref})*#{@gap})</\\1>"
  # An image whose source the scrubber removed.
  @srcless ~S{<img\s(?:(?!src=)[^>])*>}
  @placement ~r{#{@group}|#{@ref}|#{@srcless}}
  @src ~r{\ssrc="attachment:([^"]*)"}
  @valid_id ~r/\A#{@id}\z/
  @alt ~r{\salt="([^"]*)"}

  @doc """
  Rewrites sanitized HTML so references filling a paragraph or list item become
  bare markers and any other reference becomes its bracket text.
  """
  def place_markers(html) when is_binary(html) do
    Regex.replace(@placement, html, &place/3)
  end

  defp place(tag, "", _refs), do: alt_text(tag)

  defp place(whole, container, refs) do
    ids = @src |> Regex.scan(refs, capture: :all_but_first) |> Enum.map(&hd/1)

    ids
    |> Enum.all?(&Regex.match?(@valid_id, &1))
    |> markers(whole, container, ids)
  end

  defp markers(true, _whole, "p", ids), do: Enum.map_join(ids, &marker/1)
  defp markers(true, _whole, "li", ids), do: "<li>" <> Enum.map_join(ids, &marker/1) <> "</li>"
  defp markers(false, whole, _container, _ids), do: Regex.replace(@reference, whole, &alt_text/1)

  defp alt_text(tag), do: @alt |> Regex.run(tag, capture: :all_but_first) |> alt_value()

  defp alt_value([alt]), do: alt
  defp alt_value(nil), do: ""

  defp marker(id), do: ~s(<img src="attachment:#{id}" />)

  @doc "Ids of the images `html` shows inline, in order, once each."
  def inline_ids(nil), do: []

  def inline_ids(html) when is_binary(html) do
    @marker
    |> Regex.scan(html, capture: :all_but_first)
    |> Enum.map(&hd/1)
    |> Enum.uniq()
  end

  @doc """
  Replaces each marker in `html` with `render_fn.(image)` for the matching
  attached image. Markers for images no longer attached are removed.
  """
  def resolve(nil, _entry_images, _render_fn), do: nil

  def resolve(html, entry_images, render_fn) when is_binary(html) do
    images = Map.new(entry_images, &{&1.image.id, &1.image})
    Regex.replace(@marker, html, fn _marker, id -> render_image(images[id], render_fn) end)
  end

  defp render_image(nil, _render_fn), do: ""
  defp render_image(image, render_fn), do: render_fn.(image)

  @doc "The entry's attached images that its content doesn't show inline."
  def gallery_images(%{content_html: html, entry_images: entry_images}) do
    inline = MapSet.new(inline_ids(html))
    Enum.reject(entry_images, &MapSet.member?(inline, &1.image.id))
  end

  @doc "A plain figure with absolute URLs, for HTML sent off this site."
  def figure_html(image) do
    ~s(<figure><img src="#{escape(Image.public_url(image, :large))}" alt="#{escape(image.alt)}" />) <>
      figcaption(image.caption_html) <> "</figure>"
  end

  defp figcaption(nil), do: ""
  defp figcaption(html), do: "<figcaption>#{html}</figcaption>"

  defp escape(nil), do: ""
  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
