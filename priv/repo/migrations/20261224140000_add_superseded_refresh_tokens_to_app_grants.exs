defmodule Revix.Repo.Migrations.AddSupersededRefreshTokensToAppGrants do
  use Ecto.Migration

  def change do
    alter table(:app_grants) do
      add :superseded_refresh_token_hashes, {:array, :binary}, null: false, default: []
    end

    create index(:app_grants, [:superseded_refresh_token_hashes], using: :gin)
  end
end
