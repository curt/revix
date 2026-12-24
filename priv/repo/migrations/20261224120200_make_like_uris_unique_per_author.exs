defmodule Revix.Repo.Migrations.MakeLikeUrisUniquePerAuthor do
  use Ecto.Migration

  # An id is its sender's claim, so one author's can't block another's.
  def up do
    drop index(:likes, [:like_uri])
    create unique_index(:likes, [:like_uri, :author_uri])
  end

  # Not unique: authors may share an id by now.
  def down do
    drop unique_index(:likes, [:like_uri, :author_uri])
    create index(:likes, [:like_uri])
  end
end
