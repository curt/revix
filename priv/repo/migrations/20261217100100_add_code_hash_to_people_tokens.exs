defmodule Revix.Repo.Migrations.AddCodeHashToPeopleTokens do
  use Ecto.Migration

  def change do
    alter table(:people_tokens) do
      # SHA-256 of a login token's six-digit sign-in code, if it has one.
      add :code_hash, :binary
    end
  end
end
