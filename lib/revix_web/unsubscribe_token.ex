defmodule RevixWeb.UnsubscribeToken do
  @moduledoc """
  Signs and verifies the email kind and person id in unsubscribe links. Tokens
  never expire: links in old emails must keep working, and they only turn mail
  off.
  """

  # From when only digests had links. Changing it breaks every link sent.
  @salt "digest unsubscribe"

  def sign(:digest, person_id),
    do: Phoenix.Token.sign(RevixWeb.Endpoint, @salt, {"digest", person_id})

  @doc "The `{kind, person_id}` that `token` names."
  def verify(token) do
    with {:ok, payload} <-
           Phoenix.Token.verify(RevixWeb.Endpoint, @salt, token, max_age: :infinity) do
      read(payload)
    end
  end

  defp read({"digest", person_id}), do: {:ok, {:digest, person_id}}
  # Digests once signed the person id alone.
  defp read(person_id) when is_binary(person_id), do: {:ok, {:digest, person_id}}
  defp read(_payload), do: {:error, :invalid}
end
