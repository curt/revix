defmodule Revix.Ecto.Direction do
  @moduledoc """
  Whether a logged activity or ping came `:inbound` or went `:outbound`.
  """

  use Revix.Ecto.Enum, values: [:inbound, :outbound]
end
