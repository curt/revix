defmodule Revix.Ecto.NotificationSchedule do
  @moduledoc """
  How often a person gets notification digests: `:hourly`, `:daily`,
  `:weekly`, `:monthly`, or `:none`.
  """

  use Revix.Ecto.Enum, values: [:hourly, :daily, :weekly, :monthly, :none], cast_strings: true
end
