defmodule Revix.Likes.Like do
  @moduledoc """
  One like on an entry. Unliking sets `unliked_at`; `nil` means active.
  """

  use Revix.Schema
  import Ecto.Changeset
  alias Revix.Ecto.Origin
  alias Revix.Federation.ActivityIds
  alias Revix.People.Person

  schema "likes" do
    field :like_uri, :string
    field :author_uri, :string
    field :object_uri, :string
    field :origin, Origin
    field :published_at_utc, :utc_datetime
    field :published_at_local, :naive_datetime
    field :published_tz, :string
    # Soft delete: set when unliked, cleared on re-like. UTC only, no local/tz needed.
    field :unliked_at, :utc_datetime
    # The author's other ids for this like, newest first. See `ActivityIds`.
    field :undone_uris, {:array, :string}, default: []
    field :earlier_uris, {:array, :string}, default: []
    field :uri_replaced_at, :utc_datetime

    # Virtual field: the liked object entry, populated for activity feed display
    field :object, :map, virtual: true

    has_one :author, Person, foreign_key: :uri, references: :author_uri

    timestamps()
  end

  def active?(%__MODULE__{unliked_at: nil}), do: true
  def active?(_), do: false

  def create_changeset(like, attrs) do
    like
    |> cast(attrs, [
      :like_uri,
      :author_uri,
      :object_uri,
      :origin,
      :published_at_utc,
      :published_at_local,
      :published_tz
    ])
    |> validate_required([
      :like_uri,
      :author_uri,
      :object_uri,
      :origin,
      :published_at_utc,
      :published_at_local,
      :published_tz
    ])
    |> unique_constraint([:like_uri, :author_uri])
    |> unique_constraint([:author_uri, :object_uri])
  end

  def unlike_changeset(like) do
    change(like, unliked_at: DateTime.utc_now(:second))
  end

  @doc "Gives an active like a newer id, keeping track of the old one."
  def replace_uri_changeset(like, uri) do
    like
    |> ActivityIds.replace(:like_uri, uri)
    |> validate_required([:like_uri])
    |> unique_constraint([:like_uri, :author_uri])
  end

  def re_like_changeset(like, attrs) do
    like
    |> ActivityIds.reset()
    |> cast(attrs, [:like_uri, :published_at_utc, :published_at_local, :published_tz])
    |> validate_required([:like_uri, :published_at_utc, :published_at_local, :published_tz])
    |> put_change(:unliked_at, nil)
    |> unique_constraint([:like_uri, :author_uri])
  end
end
