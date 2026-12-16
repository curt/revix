defmodule Revix.Repo.Migrations.RerenderMarkdownWithMdex do
  use Ecto.Migration

  alias Revix.Markdown.Backfill

  # Local entries' HTML came from Earmark; re-render it with MDEx. Earmark's
  # output is still valid, so rollback leaves the new HTML in place.
  def up do
    Backfill.run()
  end

  def down, do: :ok
end
