defmodule Revix.Repo.Migrations.AddRefreshedAtToAppGrants do
  use Ecto.Migration

  # When the refresh token was last rotated; the replaced one may be retried
  # for a short while after.
  def change do
    alter table(:app_grants) do
      add :refreshed_at, :utc_datetime
    end
  end
end
