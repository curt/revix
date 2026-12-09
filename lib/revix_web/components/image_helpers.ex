defmodule RevixWeb.ImageHelpers do
  @moduledoc """
  Looks up persisted per-version image dimensions (`Revix.Media.ImageDimension`)
  for use as `width`/`height`/`srcset`/`sizes` `<img>` attributes.

  Returns `[]` when dimensions aren't available for a given lookup — e.g.
  before capture completes on a brand-new upload, or before a backfill runs
  for images that predate this feature — so callers degrade gracefully to a
  plain `src`-only `<img>`.
  """

  alias Revix.Uploaders.Image

  @srcset_versions [:medium, :large]

  def dimension_attrs(image, version),
    do: image |> find_dimension(version) |> size_attrs()

  defp size_attrs(nil), do: []
  defp size_attrs(%{width: w, height: h}), do: [width: w, height: h]

  @doc """
  Returns a `sizes` value for a show-page photo, which renders no wider than
  its own width or the window, and no taller than 80vh (the template's
  `max-h-[min(80vh,800px)]`; medium versions are at most 800px tall, so 80vh
  is the cap that binds). On a window shorter than 1.25x the photo's height,
  the height cap sets the width, so the browser can pick a smaller candidate.
  Without dimensions it falls back to an 800px-wide layout.
  """
  def fit_sizes(image, version),
    do: image |> find_dimension(version) |> fit_sizes_for()

  defp find_dimension(%{dimensions: dimensions}, version) when is_list(dimensions),
    do: Enum.find(dimensions, &(&1.version == version))

  defp find_dimension(_image, _version), do: nil

  defp fit_sizes_for(nil), do: "(max-width: 800px) 100vw, 800px"

  defp fit_sizes_for(%{width: w, height: h}),
    do:
      "(max-height: #{div(h * 5, 4)}px) calc(80vh * #{w} / #{h}), (max-width: #{w}px) 100vw, #{w}px"

  @doc """
  Returns `srcset`/`sizes` attributes built from `:medium`/`:large`'s real
  captured widths, or `[]` if fewer than 2 candidate widths are available —
  a single-source `srcset` offers no benefit over plain `src` and could
  confuse a browser if malformed.

  `sizes` must be supplied by the caller and should reflect its actual
  rendered layout (e.g. a full-width figure vs. a small fixed-size
  thumbnail) — there is no layout-independent default.
  """
  def srcset_attrs(%{dimensions: dimensions} = image, sizes) when is_list(dimensions) do
    case srcset_candidates(image, dimensions) do
      [] ->
        []

      [_single] ->
        []

      candidates ->
        [srcset: Enum.join(candidates, ", "), sizes: sizes]
    end
  end

  def srcset_attrs(_image, _sizes), do: []

  defp srcset_candidates(image, dimensions) do
    Enum.reduce(@srcset_versions, [], fn version, acc ->
      case Enum.find(dimensions, &(&1.version == version)) do
        nil ->
          acc

        dim ->
          url = Image.url({image.file, image}, version)
          [~s(#{url} #{dim.width}w) | acc]
      end
    end)
    |> Enum.reverse()
  end
end
