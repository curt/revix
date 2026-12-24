defmodule RevixWeb.ApiV1.IdempotencyKey do
  @moduledoc """
  The `Idempotency-Key` header of app API requests that create an entry.
  """

  import Plug.Conn, only: [get_req_header: 2]

  @doc "The header's OpenAPI parameter."
  def parameter do
    {:"Idempotency-Key",
     [
       in: :header,
       type: :string,
       required: false,
       description:
         "Makes a retry safe. Send a new unique value, such as a UUID, with each new entry " <>
           "and the same one when retrying: for 24 hours it returns the entry first created, " <>
           "whatever the retry says. 1 to 255 printable ASCII characters."
     ]}
  end

  @doc "`{:ok, {grant_id, key}}` for `Revix.AppIdempotency`, `{:ok, nil}` without a key, or an error."
  def fetch(conn), do: conn |> get_req_header("idempotency-key") |> once(conn.assigns.app_grant)

  defp once([], _grant), do: {:ok, nil}

  defp once([key], grant) do
    if key =~ ~r/\A[ -~]{1,255}\z/, do: {:ok, {grant.id, key}}, else: invalid_key()
  end

  defp once(_several, _grant), do: invalid_key()

  defp invalid_key do
    {:error, {:invalid_field, :idempotency_key, "must be 1 to 255 printable ASCII characters"}}
  end
end
