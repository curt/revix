defmodule Revix.Ecto.EncryptedBinary do
  @moduledoc """
  Binary field encrypted at rest by `Revix.Vault`.
  """

  use Cloak.Ecto.Binary, vault: Revix.Vault
end
