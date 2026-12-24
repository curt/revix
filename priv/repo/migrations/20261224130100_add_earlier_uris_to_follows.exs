defmodule Revix.Repo.Migrations.AddEarlierUrisToFollows do
  use Ecto.Migration

  def change do
    alter table(:follows) do
      add :earlier_uris, {:array, :text}, null: false, default: []
      add :uri_replaced_at, :utc_datetime
    end
  end
end
