defmodule Revix.AppAuth.Grant do
  @moduledoc """
  An app install's access: its scopes and current access and refresh token
  hashes, rotated together on each refresh. `superseded_refresh_token_hashes`
  holds refresh tokens replaced by a retry, so their reuse is noticed.
  """

  use Revix.Schema

  schema "app_grants" do
    belongs_to :person, Revix.People.Person
    field :client_id, :string
    field :device_name, :string
    field :scopes, {:array, :string}
    field :access_token_hash, :binary, redact: true
    field :access_expires_at, :utc_datetime
    field :refresh_token_hash, :binary, redact: true
    field :previous_refresh_token_hash, :binary, redact: true
    field :superseded_refresh_token_hashes, {:array, :binary}, default: [], redact: true
    field :refresh_expires_at, :utc_datetime
    field :last_used_at, :utc_datetime
    field :revoked_at, :utc_datetime
    field :refreshed_at, :utc_datetime

    timestamps()
  end
end
