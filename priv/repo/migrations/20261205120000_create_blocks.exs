defmodule Revix.Repo.Migrations.CreateBlocks do
  use Ecto.Migration

  def change do
    create table(:blocks, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11
      add :kind, :text, null: false
      # An exact actor URI for a user block, a lowercased host for a domain block.
      add :value, :text, null: false
      add :purged_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:blocks, [:kind, :value])
  end
end
