defmodule RevixWeb.Plugs.AppTokenAuth do
  @moduledoc """
  Authenticates app API requests by an OAuth access token (`Revix.AppAuth`).

  A valid token with the `:scope` option's scope (default `"read"`) assigns
  `current_scope` for its person and `app_grant`. Anything else halts with an
  RFC 6750 error: 401 `invalid_token` for a missing, unknown, revoked or
  expired token, so the app knows to refresh or sign in again, and 403
  `insufficient_scope` for a token without the scope.
  """
  @behaviour Plug

  import Plug.Conn

  alias Revix.AppAuth
  alias Revix.People.Scope
  alias RevixWeb.BearerToken

  @impl true
  def init(opts), do: Keyword.put_new(opts, :scope, "read")

  @impl true
  def call(conn, opts) do
    conn
    |> BearerToken.get()
    |> authenticate(conn, opts[:scope])
  end

  defp authenticate(nil, conn, _scope), do: deny(conn, 401, "invalid_token", [])

  defp authenticate(token, conn, scope),
    do: token |> AppAuth.verify_access_token(scope) |> authenticated(conn, scope)

  defp authenticated({:ok, grant, person}, conn, _scope) do
    conn
    |> assign(:current_scope, Scope.for_person(person))
    |> assign(:app_grant, grant)
  end

  defp authenticated({:error, :insufficient_scope}, conn, scope),
    do: deny(conn, 403, "insufficient_scope", error: "insufficient_scope", scope: scope)

  defp authenticated({:error, _reason}, conn, _scope),
    do: deny(conn, 401, "invalid_token", error: "invalid_token")

  defp deny(conn, status, error, challenge) do
    conn
    |> put_resp_header("www-authenticate", challenge(challenge))
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{error: error}))
    |> halt()
  end

  defp challenge(params) do
    [realm: "revix"]
    |> Kernel.++(params)
    |> Enum.map_join(", ", fn {key, value} -> ~s(#{key}="#{value}") end)
    |> then(&("Bearer " <> &1))
  end
end
