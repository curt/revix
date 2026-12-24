defmodule Revix.Follows.Follow do
  @moduledoc """
  One follow and its lifecycle timestamps: accepted, rejected, unfollowed.
  """

  use Revix.Schema
  import Ecto.Changeset
  alias Revix.Ecto.Origin
  alias Revix.Federation.ActivityIds

  schema "follows" do
    field :uri, :string
    field :follower_uri, :string
    field :following_uri, :string
    field :origin, Origin
    field :accepted_at, :utc_datetime
    field :rejected_at, :utc_datetime
    field :unfollowed_at, :utc_datetime
    # The follower's other ids for this follow, newest first. See `ActivityIds`.
    field :undone_uris, {:array, :string}, default: []
    field :earlier_uris, {:array, :string}, default: []
    field :uri_replaced_at, :utc_datetime

    timestamps()
  end

  def create_changeset(follow, attrs) do
    follow
    |> cast(attrs, [:uri, :follower_uri, :following_uri, :origin, :accepted_at])
    |> validate_required([:uri, :follower_uri, :following_uri, :origin])
    |> unique_constraint([:follower_uri, :following_uri])
  end

  def accept_changeset(follow) do
    change(follow, accepted_at: DateTime.utc_now(:second), rejected_at: nil)
  end

  def reject_changeset(follow) do
    change(follow, rejected_at: DateTime.utc_now(:second), accepted_at: nil)
  end

  def unfollow_changeset(follow) do
    change(follow, unfollowed_at: DateTime.utc_now(:second))
  end

  def refollow_changeset(follow) do
    follow
    |> ActivityIds.reset()
    |> change(unfollowed_at: nil, accepted_at: nil, rejected_at: nil)
  end

  def uri_changeset(follow, uri) do
    follow
    |> change(uri: uri)
    |> validate_required([:uri])
  end

  @doc "Gives an active follow a newer id, keeping track of the old one."
  def replace_uri_changeset(follow, uri) do
    follow
    |> ActivityIds.replace(:uri, uri)
    |> validate_required([:uri])
  end

  # Re-following a local person: clear the soft-delete/reject and accept in one step,
  # since a local follow never waits on a federated Accept.
  def local_refollow_changeset(follow) do
    change(follow,
      unfollowed_at: nil,
      rejected_at: nil,
      accepted_at: DateTime.utc_now(:second)
    )
  end

  def active?(%__MODULE__{unfollowed_at: nil, rejected_at: nil}), do: true
  def active?(_), do: false
end
