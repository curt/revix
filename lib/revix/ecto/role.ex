defmodule Revix.Ecto.Role do
  @moduledoc """
  A person's role: `:user`, `:contributor`, or `:owner`.
  """

  use Revix.Ecto.Enum, values: [:user, :contributor, :owner]
end
