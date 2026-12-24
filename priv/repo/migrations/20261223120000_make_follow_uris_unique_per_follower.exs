defmodule Revix.Repo.Migrations.MakeFollowUrisUniquePerFollower do
  use Ecto.Migration

  # An id is its sender's claim, so one follower's can't block another's.
  # `uri` comes first to serve lookups by id alone.
  def up do
    drop index(:follows, [:uri])
    create unique_index(:follows, [:uri, :follower_uri])
  end

  # Not unique: followers may share an id by now.
  def down do
    drop unique_index(:follows, [:uri, :follower_uri])
    create index(:follows, [:uri])
  end
end
