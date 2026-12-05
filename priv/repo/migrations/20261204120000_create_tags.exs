defmodule Revix.Repo.Migrations.CreateTags do
  use Ecto.Migration

  def change do
    create table(:tags, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11
      add :uri, :text
      add :author_uri, :text, null: false
      add :name, :text, null: false
      add :slug, :text, null: false
      # The name's hashtag, lowercased: the key for matching across servers.
      add :hashtag, :text
      add :content, :text
      add :content_html, :text
      add :origin, :text, null: false, default: "local"

      timestamps(type: :utc_datetime)
    end

    # Remote tags are reached by id, so only local slugs must be unique.
    create unique_index(:tags, [:author_uri, :slug], where: "origin = 'local'")
    create unique_index(:tags, [:author_uri, :hashtag])
    create index(:tags, [:slug])
    create index(:tags, [:hashtag])
    create index(:tags, [:uri])

    create table(:entry_tags, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :entry_id, references(:entries, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :tag_id, references(:tags, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      timestamps(type: :utc_datetime)
    end

    create unique_index(:entry_tags, [:entry_id, :tag_id])
    create index(:entry_tags, [:tag_id])

    create table(:trace_tags, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :trace_id, references(:traces, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :tag_id, references(:tags, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      timestamps(type: :utc_datetime)
    end

    create unique_index(:trace_tags, [:trace_id, :tag_id])
    create index(:trace_tags, [:tag_id])
  end
end
