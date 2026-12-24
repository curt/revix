defmodule RevixWeb.BearerToken do
  @moduledoc """
  Reads the token from a request's `Authorization: Bearer` header
  (RFC 6750), for the plugs that authenticate API requests.
  """

  import Plug.Conn

  @doc "The bearer token, or nil when there is none."
  def get(conn) do
    conn
    |> get_req_header("authorization")
    |> List.first("")
    |> String.split(" ", parts: 2)
    |> token_from_header()
  end

  defp token_from_header([scheme, token]),
    do: if(String.downcase(scheme) == "bearer", do: String.trim(token))

  defp token_from_header(_parts), do: nil
end
