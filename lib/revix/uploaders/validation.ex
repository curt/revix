defmodule Revix.Uploaders.Validation do
  @moduledoc """
  Upload checks by content, not just extension: image magic bytes and a GPX
  header.
  """

  @doc """
  Validates that a file's extension is in `allowed_extensions` and that its
  content (magic bytes) matches one of `allowed_types`.

  `allowed_extensions` — list of lowercase extensions including the dot, e.g. ~w(.jpg .jpeg .png)
  `allowed_types`      — ExImageInfo type atoms, e.g. [:jpeg, :gif, :png, :webp]
  """
  def validate_image(file, allowed_extensions, allowed_types) do
    extension = file.file_name |> Path.extname() |> String.downcase()

    with true <- extension in allowed_extensions,
         {:ok, bytes} <- File.read(file.path),
         type <- ExImageInfo.seems?(bytes),
         true <- type in allowed_types do
      :ok
    else
      _ -> {:error, "invalid file type"}
    end
  end

  @doc """
  Validates that a file has a `.gpx` extension and that its first kilobyte,
  after any byte-order mark and whitespace, opens an XML or `<gpx>` document
  with a `<gpx` root. The parser still refuses anything that is not GPX; this
  check keeps other files out of storage.
  """
  def validate_gpx(file) do
    with true <- file.file_name |> Path.extname() |> String.downcase() == ".gpx",
         {:ok, head} <- read_head(file.path, 1024),
         true <- gpx_head?(head) do
      :ok
    else
      _ -> {:error, "invalid file type"}
    end
  end

  defp read_head(path, bytes) do
    case File.open(path, [:read, :binary], &IO.binread(&1, bytes)) do
      {:ok, data} when is_binary(data) -> {:ok, data}
      _ -> :error
    end
  end

  defp gpx_head?(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: gpx_head?(rest)

  defp gpx_head?(head) do
    trimmed = String.trim_leading(head)

    (String.starts_with?(trimmed, "<?xml") or String.starts_with?(trimmed, "<gpx")) and
      String.contains?(trimmed, "<gpx")
  end
end
