defmodule Revix.Uploaders.Convert do
  @moduledoc """
  ImageMagick transforms with decode limits, so a hostile image can't exhaust
  the server's memory, disk or time.
  """

  # These options go before the input so they apply during decoding. Memory
  # stays small; large photos spill their pixel cache to disk instead.
  @decode_limits ~w(-limit width 12000 -limit height 12000 -limit list-length 64
                    -limit memory 64MiB -limit map 128MiB -limit disk 1GiB
                    -limit thread 1 -limit time 8)

  @doc """
  The ImageMagick program to run: `magick` where ImageMagick 7 provides it,
  else the older `convert`.
  """
  def executable(find \\ &System.find_executable/1)
  def executable(find), do: if(find.("magick"), do: :magick, else: :convert)

  @doc "A Waffle transform running ImageMagick with `options`, keeping the input's format."
  def bounded(options) when is_list(options), do: {executable(), command(options, [])}

  @doc """
  A Waffle transform running ImageMagick with `options` into `format`.

  `decode_size: "WxH"` lets the JPEG decoder downscale to at least that size
  while reading, for versions far smaller than the original.
  """
  def bounded(options, format, opts \\ []) when is_list(options) and is_atom(format),
    do: {executable(), command(options, opts), format}

  defp command(options, opts) do
    pre_input = @decode_limits ++ decode_hint(Keyword.get(opts, :decode_size))
    fn input, output -> pre_input ++ [input | options] ++ [output] end
  end

  defp decode_hint(nil), do: []
  defp decode_hint(size), do: ["-define", "jpeg:size=#{size}"]
end
