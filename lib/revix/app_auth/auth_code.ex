defmodule Revix.AppAuth.AuthCode do
  @moduledoc """
  A one-time OAuth authorization code with its PKCE challenge. Only its
  SHA-256 hash is stored.
  """

  use Revix.Schema

  schema "app_auth_codes" do
    belongs_to :person, Revix.People.Person
    field :code_hash, :binary, redact: true
    field :client_id, :string
    field :redirect_uri, :string
    field :scopes, {:array, :string}
    field :code_challenge, :string
    field :expires_at, :utc_datetime

    timestamps()
  end
end
