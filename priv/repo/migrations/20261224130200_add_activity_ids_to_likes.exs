defmodule Revix.Repo.Migrations.AddActivityIdsToLikes do
  use Ecto.Migration

  def change do
    alter table(:likes) do
      add :undone_uris, {:array, :text}, null: false, default: []
      add :earlier_uris, {:array, :text}, null: false, default: []
      add :uri_replaced_at, :utc_datetime
    end
  end
end
