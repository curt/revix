defmodule Revix.Repo.Migrations.AddVisibilityToEntries do
  use Ecto.Migration

  def change do
    # Existing rows default to "public", so historical entries keep their
    # current visibility.
    alter table(:entries) do
      add :visibility, :text, null: false, default: "public"
    end

    create index(:entries, [:visibility])
  end
end
