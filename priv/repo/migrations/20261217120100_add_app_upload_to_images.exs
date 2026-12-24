defmodule Revix.Repo.Migrations.AddAppUploadToImages do
  use Ecto.Migration

  def change do
    alter table(:images) do
      add :app_upload, :boolean, null: false, default: false
    end
  end
end
