defmodule RevixWeb.RawBodyReader do
  @moduledoc """
  Keeps the raw request body in `conn.assigns[:raw_body]` for HTTP signature
  verification, since `Plug.Parsers` consumes it.
  """

  def read_body(conn, opts) do
    {:ok, body, conn} = Plug.Conn.read_body(conn, opts)
    conn = update_in(conn.assigns[:raw_body], &((&1 || "") <> body))
    {:ok, body, conn}
  end
end
