defmodule Revix.Repo.Migrations.CreateAppAuth do
  use Ecto.Migration

  def change do
    create table(:app_auth_codes, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :person_id, references(:people, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      # SHA-256 of the code; the code itself only travels in the redirect.
      add :code_hash, :binary, null: false
      add :client_id, :text, null: false
      add :redirect_uri, :text, null: false
      add :scopes, {:array, :text}, null: false
      # PKCE S256 challenge.
      add :code_challenge, :text, null: false
      add :expires_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:app_auth_codes, [:code_hash])
    create index(:app_auth_codes, [:expires_at])

    # One row per signed-in app install.
    create table(:app_grants, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :person_id, references(:people, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :client_id, :text, null: false
      add :device_name, :text, null: false
      add :scopes, {:array, :text}, null: false
      add :access_token_hash, :binary, null: false
      add :access_expires_at, :utc_datetime, null: false
      add :refresh_token_hash, :binary, null: false
      # The refresh token this one replaced; presenting it again revokes the grant.
      add :previous_refresh_token_hash, :binary
      add :refresh_expires_at, :utc_datetime, null: false
      add :last_used_at, :utc_datetime
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:app_grants, [:access_token_hash])
    create unique_index(:app_grants, [:refresh_token_hash])
    create index(:app_grants, [:previous_refresh_token_hash])
    create index(:app_grants, [:person_id])
  end
end
