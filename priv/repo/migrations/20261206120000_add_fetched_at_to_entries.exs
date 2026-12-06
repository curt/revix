defmodule Revix.Repo.Migrations.AddFetchedAtToEntries do
  use Ecto.Migration

  def change do
    alter table(:entries) do
      # Set when the owner pulled a remote entry in by URL rather than having it
      # delivered; untouched fetched entries are purged after a grace period.
      add :fetched_at, :utc_datetime
    end

    create index(:entries, [:fetched_at], where: "fetched_at IS NOT NULL")
  end
end
