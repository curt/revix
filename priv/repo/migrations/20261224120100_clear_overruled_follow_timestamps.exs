defmodule Revix.Repo.Migrations.ClearOverruledFollowTimestamps do
  use Ecto.Migration

  import Ecto.Query

  # Accept and Reject used to leave each other's timestamp set. The later one
  # stands; a tie counts as rejected.
  def up, do: backfill(repo())

  @doc false
  def backfill(repo) do
    overruled =
      from(f in "follows", where: not is_nil(f.accepted_at) and not is_nil(f.rejected_at))

    repo.update_all(from(f in overruled, where: f.accepted_at > f.rejected_at),
      set: [rejected_at: nil]
    )

    repo.update_all(overruled, set: [accepted_at: nil])
  end

  def down, do: :ok
end
