defmodule Revix.ApiTokens.ApiToken do
  @moduledoc """
  An owner's import API token. Only its SHA-256 hash is stored.
  """

  use Revix.Schema
  import Ecto.Changeset

  @max_days 365

  schema "api_tokens" do
    belongs_to :person, Revix.People.Person
    field :name, :string
    field :token_hash, :binary, redact: true
    field :scopes, {:array, :string}, default: ["import"]
    field :expires_at, :utc_datetime
    field :last_used_at, :utc_datetime
    field :revoked_at, :utc_datetime
    field :expires_in_days, :integer, virtual: true, default: 30

    timestamps()
  end

  @doc "The fields a person fills in: a name and how many days the token lasts."
  def changeset(token, attrs) do
    token
    |> cast(attrs, [:name, :expires_in_days])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :expires_in_days])
    |> validate_length(:name, max: 100)
    |> validate_number(:expires_in_days, greater_than: 0, less_than_or_equal_to: @max_days)
  end
end
