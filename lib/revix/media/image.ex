defmodule Revix.Media.Image do
  use Revix.Schema
  use Waffle.Ecto.Schema
  import Ecto.Changeset
  import Revix.Ecto.StorableText, only: [validate_storable: 2]

  schema "images" do
    field :file, Revix.Uploaders.Image.Type
    field :storage_key, :string, default: ""
    field :alt, :string
    field :caption, :string
    field :caption_html, :string
    field :content_type, :string
    field :original_filename, :string
    field :author_uri, :string
    # Uploaded ahead of its entry; purged if never attached.
    field :app_upload, :boolean, default: false

    has_many :entry_images, Revix.Media.EntryImage
    has_many :entries, through: [:entry_images, :entry]
    has_many :dimensions, Revix.Media.ImageDimension

    timestamps()
  end

  def update_changeset(image, attrs) do
    image
    |> cast(attrs, [:alt, :caption])
    |> validate_storable([:alt, :caption])
    |> maybe_convert_caption_to_html()
  end

  def changeset(image, attrs) do
    image
    |> cast(attrs, [:alt, :caption, :author_uri, :content_type, :original_filename])
    |> validate_required([:author_uri])
    |> validate_storable([:alt, :caption, :content_type, :original_filename])
    |> cast_attachments(attrs, [:file])
    |> validate_required([:file])
    |> maybe_convert_caption_to_html()
  end

  defp maybe_convert_caption_to_html(changeset) do
    case fetch_change(changeset, :caption) do
      :error ->
        changeset

      {:ok, nil} ->
        put_change(changeset, :caption_html, nil)

      {:ok, caption} ->
        put_change(changeset, :caption_html, Revix.Markdown.to_safe_html(caption))
    end
  end
end
