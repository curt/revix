defmodule Revix.Ecto.Origin do
  @moduledoc """
  Where a row came from: `:local`, created here, or `:remote`, received over
  federation.
  """

  use Revix.Ecto.Enum, values: [:local, :remote]
end
