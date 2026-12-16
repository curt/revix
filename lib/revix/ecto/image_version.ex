defmodule Revix.Ecto.ImageVersion do
  @moduledoc """
  Resized image versions whose dimensions are stored: `:large` and `:medium`.
  """

  use Revix.Ecto.Enum, values: [:large, :medium]
end
