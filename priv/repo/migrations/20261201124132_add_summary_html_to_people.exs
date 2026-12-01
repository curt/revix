defmodule Revix.Repo.Migrations.AddSummaryHtmlToPeople do
  use Ecto.Migration

  def change do
    alter table(:people) do
      add :summary_html, :text
    end
  end
end
