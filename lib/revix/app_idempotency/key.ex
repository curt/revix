defmodule Revix.AppIdempotency.Key do
  @moduledoc """
  An idempotency key an app sent, and the entry the request created.
  """

  use Revix.Schema

  schema "app_reply_keys" do
    belongs_to :grant, Revix.AppAuth.Grant
    belongs_to :entry, Revix.Entries.Entry
    field :key, :string

    timestamps(updated_at: false)
  end
end
