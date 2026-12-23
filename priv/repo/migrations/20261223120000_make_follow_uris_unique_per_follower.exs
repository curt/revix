defmodule Revix.Repo.Migrations.MakeFollowUrisUniquePerFollower do
  use Ecto.Migration

  # An id is its sender's claim, so one follower's can't block another's.
  # `uri` comes first to serve lookups by id alone.
  def change do
    drop unique_index(:follows, [:uri])
    create unique_index(:follows, [:uri, :follower_uri])
  end
end
