defmodule Revix.Ecto.NotificationType do
  @moduledoc """
  What a notification is about, such as a reply, a like, or a new registration.
  """

  use Revix.Ecto.Enum,
    values: [:owner_entry, :followed_entry, :companion_tag, :reply, :like, :registration]
end
