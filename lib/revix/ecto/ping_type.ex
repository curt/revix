defmodule Revix.Ecto.PingType do
  @moduledoc """
  Whether a ping record is a `:ping` or the `:pong` answering one.
  """

  use Revix.Ecto.Enum, values: [:ping, :pong]
end
