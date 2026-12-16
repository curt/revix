defmodule RevixWeb.RawBodyReader do
  @moduledoc """
  Keeps the raw request body in `conn.assigns[:raw_body]` for HTTP signature
  verification, since `Plug.Parsers` consumes it.
  """

  # A partial or failed read goes back untouched, so Plug.Parsers can answer
  # 413 or 400.
  def read_body(conn, opts), do: conn |> Plug.Conn.read_body(opts) |> keep_raw_body()

  defp keep_raw_body({:ok, body, conn}),
    do: {:ok, body, update_in(conn.assigns[:raw_body], &((&1 || "") <> body))}

  defp keep_raw_body(other), do: other
end
