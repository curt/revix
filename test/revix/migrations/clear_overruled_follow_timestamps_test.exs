defmodule Revix.Repo.Migrations.ClearOverruledFollowTimestampsTest do
  use Revix.DataCase, async: true

  alias Revix.Ecto.Base58Id
  alias Revix.Follows.Follow

  unless Code.ensure_loaded?(Revix.Repo.Migrations.ClearOverruledFollowTimestamps) do
    Code.require_file("priv/repo/migrations/20261224120100_clear_overruled_follow_timestamps.exs")
  end

  @earlier ~U[2026-12-01 10:00:00Z]
  @later ~U[2026-12-02 10:00:00Z]

  defp insert_follow(accepted_at, rejected_at) do
    id = Base58Id.autogenerate()

    Repo.insert!(%Follow{
      id: id,
      uri: "https://revix.example/follows/#{id}",
      follower_uri: "https://revix.example/people/#{id}",
      following_uri: "https://remote.example.com/users/alice",
      origin: :local,
      accepted_at: accepted_at,
      rejected_at: rejected_at
    }).id
  end

  test "keeps the later timestamp, or the rejection on a tie" do
    cases = [
      {{@earlier, @later}, {nil, @later}},
      {{@later, @earlier}, {@later, nil}},
      {{@later, @later}, {nil, @later}},
      {{@later, nil}, {@later, nil}},
      {{nil, @later}, {nil, @later}}
    ]

    rows =
      for {{accepted, rejected}, kept} <- cases, do: {insert_follow(accepted, rejected), kept}

    Revix.Repo.Migrations.ClearOverruledFollowTimestamps.backfill(Repo)

    for {id, kept} <- rows do
      follow = Repo.get!(Follow, id)
      assert {follow.accepted_at, follow.rejected_at} == kept
    end
  end
end
