defmodule Revix.Ecto.Base58Id do
  @moduledoc """
  11-character Base58 ids, random and URL-safe, used for every primary and
  foreign key. The `ecto_base58` library's `EctoBase58.Id64` under Revix's name.
  """

  use Ecto.Type

  alias EctoBase58.Id64

  @impl true
  defdelegate type, to: Id64

  @impl true
  defdelegate cast(value), to: Id64

  @impl true
  defdelegate load(value), to: Id64

  @impl true
  defdelegate dump(value), to: Id64

  @impl true
  defdelegate embed_as(format), to: Id64

  @impl true
  defdelegate autogenerate, to: Id64
end
