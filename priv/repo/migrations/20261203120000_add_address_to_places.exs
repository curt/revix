defmodule Revix.Repo.Migrations.AddAddressToPlaces do
  use Ecto.Migration

  def change do
    alter table(:places) do
      add :street_address, :text
      add :locality, :text
      add :region, :text
      add :postal_code, :text
      add :country_name, :text
    end
  end
end
