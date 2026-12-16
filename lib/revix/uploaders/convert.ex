defmodule Revix.Uploaders.Convert do
  @moduledoc """
  ImageMagick `convert` transforms with decode limits, so a hostile image
  can't exhaust the server's memory, disk or time.
  """

  # These options go before the input so they apply during decoding.
  @decode_limits ~w(-limit width 12000 -limit height 12000 -limit list-length 64
                    -limit memory 64MiB -limit map 128MiB -limit disk 128MiB
                    -limit thread 1 -limit time 8)

  @doc "A Waffle transform running `convert` with `options` into `format`."
  def bounded(options, format) when is_list(options) and is_atom(format) do
    {:convert, fn input, output -> @decode_limits ++ [input | options] ++ [output] end, format}
  end
end
