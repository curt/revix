defmodule Revix.AppAuth.Client do
  @moduledoc """
  A native app allowed to request OAuth tokens, read from the
  `:app_auth_clients` config. Every client is public, so it proves itself
  with PKCE rather than a secret.
  """

  defstruct [:id, :name, :redirect_uris]

  def fetch(id) do
    :revix
    |> Application.fetch_env!(:app_auth_clients)
    |> Map.get(id)
    |> found(id)
  end

  defp found(%{name: name, redirect_uris: uris}, id),
    do: {:ok, %__MODULE__{id: id, name: name, redirect_uris: uris}}

  defp found(nil, _id), do: {:error, :invalid_client}
end
