defmodule Revix.Repo.Migrations.AllowFollowUrisForSeveralPeople do
  use Ecto.Migration

  # A follower may use one id for several people.
  def up do
    drop index(:follows, [:uri, :follower_uri])
    create index(:follows, [:uri, :follower_uri])
  end

  # Stays non-unique: ids may be shared by now.
  def down, do: :ok
end
