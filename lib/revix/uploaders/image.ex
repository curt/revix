defmodule Revix.Uploaders.Image do
  @moduledoc """
  Waffle definition for entry images: the original kept as uploaded, plus
  large, medium, and thumb JPEGs.
  """

  use Waffle.Definition
  use Waffle.Ecto.Definition

  import Revix.Uploaders.Validation

  @versions [:original, :large, :medium, :thumb]

  # Versions whose dimensions are written as S3 metadata here and read back by
  # Revix.Media; ImageVersion is the single list of dimension-tracked versions.
  @dimension_versions Revix.Ecto.ImageVersion.values()

  # These options go before the input so they apply during decoding.
  @decode_limits ~w(-limit width 12000 -limit height 12000 -limit list-length 64
                    -limit memory 64MiB -limit map 128MiB -limit disk 128MiB
                    -limit thread 1 -limit time 8)

  @thumb_size 300

  @doc "Edge length of the square `:thumb` version, for `<img>` width/height."
  def thumb_size, do: @thumb_size

  def validate({file, _}) do
    validate_image(
      file,
      ~w(.jpg .jpeg .gif .png .webp),
      [:jpeg, :gif, :png, :webp]
    )
  end

  def transform(:original, _), do: :noaction

  def transform(:large, _) do
    bounded_transform(~w(-auto-orient -strip -resize 1200x1200> -quality 85 -format jpg))
  end

  def transform(:medium, _) do
    bounded_transform(~w(-auto-orient -strip -resize 800x800> -quality 85 -format jpg))
  end

  def transform(:thumb, _) do
    size = "#{@thumb_size}x#{@thumb_size}"

    bounded_transform(
      ~w(-auto-orient -strip -thumbnail #{size}^ -gravity center -extent #{size} -format jpg)
    )
  end

  defp bounded_transform(options) do
    {:convert, fn input, output -> @decode_limits ++ [input | options] ++ [output] end, :jpg}
  end

  @doc """
  The MIME type of the file served for `version`. Every transform converts to
  JPEG, so only `:original` keeps the upload's own type.
  """
  def served_content_type(image, :original), do: image.content_type
  def served_content_type(_image, _version), do: "image/jpeg"

  def filename(version, _) do
    version
  end

  def storage_dir(_version, {_file, image}), do: storage_path(image)

  def storage_path(%{id: id, storage_key: key}) when is_binary(key) and key != "",
    do: "uploads/images/#{id}/#{key}"

  def storage_path(%{id: id}), do: "uploads/images/#{id}"

  def s3_object_headers(version, {file, _scope}) do
    [content_type: MIME.from_path(file.file_name)]
    |> Keyword.merge(meta_dimensions(version, file))
  end

  defp meta_dimensions(version, file) when version in @dimension_versions do
    case File.read(file.path) do
      {:ok, binary} ->
        case ExImageInfo.info(binary) do
          {_mime, width, height, _variant} ->
            [meta: [{"width", to_string(width)}, {"height", to_string(height)}]]

          nil ->
            []
        end

      {:error, _} ->
        []
    end
  end

  defp meta_dimensions(_version, _file), do: []

  def public_url(image, version) do
    case url({image.file, image}, version) do
      "//" <> _ = u -> u
      "/" <> _ = path -> Revix.URLs.absolute_url(path)
      u -> u
    end
  end
end
