defmodule Revix.Follows.Behaviour do
  @moduledoc """
  The `Revix.Follows` functions inbound workers call, so tests can mock them.
  """

  alias Revix.Follows.Follow

  @callback undo_inbound_follow_by_uri(
              follower_uri :: String.t(),
              follow_uri :: String.t(),
              following_uri :: String.t() | nil
            ) ::
              {:ok, [Follow.t()]} | {:error, :not_found} | {:error, Ecto.Changeset.t()}

  @callback undo_inbound_follow(follower_uri :: String.t(), following_uri :: String.t()) ::
              {:ok, [Follow.t()]} | {:error, :not_found} | {:error, Ecto.Changeset.t()}
end
