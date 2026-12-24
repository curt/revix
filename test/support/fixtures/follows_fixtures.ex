defmodule Revix.FollowsFixtures do
  @moduledoc """
  Test helpers for follows.
  """

  alias Revix.Follows.Follow
  alias Revix.Repo

  @doc "An accepted, active follow, unless `attrs` say otherwise."
  def follow_fixture(follower_uri, following_uri, attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Follow{
      id: id,
      uri: "https://example.com/follows/#{id}",
      follower_uri: follower_uri,
      following_uri: following_uri,
      origin: :local,
      accepted_at: DateTime.utc_now(:second)
    }
    |> Ecto.Changeset.change(attrs)
    |> Repo.insert!()
  end
end
