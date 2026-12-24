defmodule Revix.Repo.Migrations.CreateAppReplyKeys do
  use Ecto.Migration

  def change do
    # Idempotency keys: which reply an app's request already posted.
    create table(:app_reply_keys, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :grant_id, references(:app_grants, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :entry_id, references(:entries, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :key, :text, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:app_reply_keys, [:grant_id, :key])
    create index(:app_reply_keys, [:entry_id])
    create index(:app_reply_keys, [:inserted_at])
  end
end
