defmodule Revix.Repo.Migrations.AddUndoneUrisToFollows do
  use Ecto.Migration

  def change do
    alter table(:follows) do
      add :undone_uris, {:array, :text}, null: false, default: []
    end
  end
end
