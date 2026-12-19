defmodule RevixWeb.DigestUnsubscribeToken do
  @moduledoc """
  Signs and verifies the person id in digest unsubscribe links. Tokens never
  expire: links in old digests must keep working, and they only turn mail off.
  """

  @salt "digest unsubscribe"

  def sign(person_id), do: Phoenix.Token.sign(RevixWeb.Endpoint, @salt, person_id)

  def verify(token),
    do: Phoenix.Token.verify(RevixWeb.Endpoint, @salt, token, max_age: :infinity)
end
