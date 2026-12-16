defmodule Revix.Ecto.Visibility do
  @moduledoc """
  Who may see a checkin or post.

  - `:public` — everyone, including anonymous visitors and remote instances
  - `:instance` — any signed-in local user; not federated off-instance
  - `:followers` — the author and their accepted followers; federated to the
    followers collection only
  - `:private` — the author only; never federated
  """
  use Revix.Ecto.Enum, values: [:private, :followers, :instance, :public], cast_strings: true
end
