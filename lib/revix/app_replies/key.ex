defmodule Revix.AppReplies.Key do
  @moduledoc """
  An idempotency key an app sent with a reply, and the reply it posted.
  """

  use Revix.Schema

  schema "app_reply_keys" do
    belongs_to :grant, Revix.AppAuth.Grant
    belongs_to :entry, Revix.Entries.Entry
    field :key, :string

    timestamps(updated_at: false)
  end
end
