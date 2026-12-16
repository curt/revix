defmodule Revix.Ecto.PingStatus do
  @moduledoc """
  Delivery state of a ping or pong: `:pending`, `:delivered`, or `:failed`.
  """

  use Revix.Ecto.Enum, values: [:pending, :delivered, :failed]
end
