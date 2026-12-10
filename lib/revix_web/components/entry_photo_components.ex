defmodule RevixWeb.EntryPhotoComponents do
  @moduledoc """
  An entry's content and photos on its show page: photos the content
  references inline render in place (see `Revix.Entries.InlineImages`), the
  rest in the gallery after it.
  """

  use Phoenix.Component

  import RevixWeb.ImageHelpers

  alias Phoenix.HTML.Safe
  alias Revix.Entries.InlineImages
  alias Revix.Uploaders.Image

  attr :entry, :map, required: true

  def entry_content(assigns) do
    ~H"""
    <div :if={@entry.content_html} class="content e-content">
      {Phoenix.HTML.raw(content_with_photos(@entry))}
    </div>
    """
  end

  attr :entry, :map, required: true

  def entry_gallery(assigns) do
    assigns = assign(assigns, :entry_images, InlineImages.gallery_images(assigns.entry))

    ~H"""
    <div :if={@entry_images != []} class="entry-gallery">
      <.entry_photo :for={entry_image <- @entry_images} image={entry_image.image} />
    </div>
    """
  end

  attr :image, :map, required: true

  def entry_photo(assigns) do
    ~H"""
    <figure class="my-4 mx-auto w-fit">
      <a href={Image.url({@image.file, @image}, :large)}>
        <img
          src={Image.url({@image.file, @image}, :medium)}
          alt={@image.alt || ""}
          class="entry-photo rounded max-w-full h-auto max-h-[min(80vh,800px)] w-auto u-photo"
          loading="lazy"
          {dimension_attrs(@image, :medium)}
          {srcset_attrs(@image, fit_sizes(@image, :medium))}
        />
      </a>
      <figcaption
        :if={@image.caption_html}
        class="entry-photo-caption my-1 font-serif text-base text-center text-base-content/80 [&_p]:my-0"
      >
        {Phoenix.HTML.raw(@image.caption_html)}
      </figcaption>
    </figure>
    """
  end

  @doc "The entry's content HTML with its inline photos in place."
  def content_with_photos(entry),
    do: InlineImages.resolve(entry.content_html, entry.entry_images, &photo_html/1)

  defp photo_html(image) do
    %{image: image}
    |> entry_photo()
    |> Safe.to_iodata()
    |> IO.iodata_to_binary()
  end
end
