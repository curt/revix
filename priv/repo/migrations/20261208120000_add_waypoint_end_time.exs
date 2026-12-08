defmodule Revix.Repo.Migrations.AddWaypointEndTime do
  use Ecto.Migration

  def change do
    alter table(:waypoints) do
      add :end_time_utc, :utc_datetime
    end
  end
end
