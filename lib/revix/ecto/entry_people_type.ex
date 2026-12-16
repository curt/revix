defmodule Revix.Ecto.EntryPeopleType do
  @moduledoc """
  How a person is linked to an entry. Only `:companion` so far.
  """

  use Revix.Ecto.Enum, values: [:companion]
end
