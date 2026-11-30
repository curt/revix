defmodule Revix.Uploaders.Gpx do
  @moduledoc """
  Stores a trace's GPX files: the raw upload as `raw.gpx` and the normalized
  output as `trace.gpx`, side by side under `uploads/traces/:id`. The stored
  name comes from the file handed in, so the context names its temp files
  accordingly.
  """
  use Waffle.Definition
  use Waffle.Ecto.Definition

  import Revix.Uploaders.Validation

  @versions [:original]
  # One version, so nothing to gain from storing it in a separate task, and
  # storing inline lets a storage error reach the caller.
  @async false

  def validate({file, _scope}), do: validate_gpx(file)

  def filename(_version, {file, _scope}), do: Path.rootname(file.file_name)

  def storage_dir(_version, {_file, trace}), do: "uploads/traces/#{trace.id}"

  def s3_object_headers(_version, _file_and_scope), do: [content_type: "application/gpx+xml"]

  @doc "The absolute URL of the trace's `:file` (normalized) or `:raw_file`."
  def public_url(trace, field) do
    case url({Map.fetch!(trace, field), trace}) do
      "/" <> _ = path -> absolute(path)
      url -> url
    end
  end

  defp absolute("//" <> _ = url), do: url
  defp absolute(path), do: Revix.URLs.absolute_url(path)
end
