defmodule Revix.Ecto.BlockKind do
  @moduledoc """
  What a block matches: `:user`, one actor URI, or `:domain`, a host and its
  subdomains.
  """

  use Revix.Ecto.Enum, values: [:user, :domain], cast_strings: true
end
