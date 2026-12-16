defmodule Revix.Ecto.EntryType do
  @moduledoc """
  Kind of entry: `:checkin`, `:post`, `:note`, or `:event`.
  """

  use Revix.Ecto.Enum, values: [:post, :note, :checkin, :event]
end
