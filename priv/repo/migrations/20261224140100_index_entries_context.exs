defmodule Revix.Repo.Migrations.IndexEntriesContext do
  use Ecto.Migration

  def change do
    create index(:entries, [:context])
  end
end
