defmodule Revix.Ecto.OsmElementType do
  @moduledoc """
  OpenStreetMap element type: `:node`, `:way`, or `:relation`.
  """

  use Revix.Ecto.Enum, values: [:node, :way, :relation], cast_strings: true
end
