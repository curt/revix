defmodule Revix.Repo.Migrations.AddImageStorageKey do
  use Ecto.Migration

  def change do
    alter table(:images) do
      add :storage_key, :text, default: "", null: false
    end
  end
end
