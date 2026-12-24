defmodule Revix.Ecto.NotificationSchedule do
  @moduledoc """
  How often a person gets notification digests: `:hourly`, `:daily`,
  `:weekly`, `:monthly`, or `:none`. `:none` means no optional email of any
  kind, not only digests; sign-in and account email still go.
  """

  use Revix.Ecto.Enum, values: [:hourly, :daily, :weekly, :monthly, :none], cast_strings: true
end
