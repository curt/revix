defmodule Revix.Repo.Migrations.AddPublicKeyIdToPeople do
  use Ecto.Migration

  def change do
    # The key id a remote actor's document claims, so a signature's keyId
    # can be matched to its owner without fetching the key.
    alter table(:people) do
      add :public_key_id, :text
    end

    create index(:people, [:public_key_id])
  end
end
