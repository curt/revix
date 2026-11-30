defmodule Revix.Repo.Migrations.CreateTraces do
  use Ecto.Migration

  def change do
    create table(:traces, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11
      add :author_uri, :text, null: false
      add :name, :text, null: false
      add :original_filename, :text
      add :raw_file, :text, null: false
      add :file, :text, null: false
      add :distance_meters, :float, null: false, default: 0.0

      add :starts_at_utc, :utc_datetime, null: false
      add :starts_at_local, :naive_datetime, null: false
      add :starts_tz, :text, null: false
      add :ends_at_utc, :utc_datetime, null: false
      add :ends_at_local, :naive_datetime, null: false
      add :ends_tz, :text, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:traces, [:author_uri])
    create index(:traces, [:starts_at_utc])

    create table(:waypoints, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :trace_id, references(:traces, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :kind, :text, null: false
      add :name, :text
      add :coordinates, :"geography(point, 4326)", null: false
      add :ele, :float
      add :time_utc, :utc_datetime
      add :position, :integer, null: false, default: 0
      add :place_uri, :text

      timestamps(type: :utc_datetime)
    end

    create index(:waypoints, [:trace_id, :position])
    create index(:waypoints, [:place_uri])

    create table(:entry_traces, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :entry_id, references(:entries, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :trace_id, references(:traces, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :position, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:entry_traces, [:entry_id, :trace_id])
    create index(:entry_traces, [:trace_id])
  end
end
