defmodule Revix.Repo.Migrations.CreateApiTokens do
  use Ecto.Migration

  def change do
    create table(:api_tokens, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11
      # Deleting a person deletes their tokens.
      add :person_id, references(:people, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :name, :text, null: false
      # SHA-256 of the token; the token itself is shown once and never stored.
      add :token_hash, :binary, null: false
      add :scopes, {:array, :text}, null: false, default: ["import"]
      add :expires_at, :utc_datetime, null: false
      add :last_used_at, :utc_datetime
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:api_tokens, [:token_hash])
    create index(:api_tokens, [:person_id])
  end
end
