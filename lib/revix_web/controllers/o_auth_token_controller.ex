defmodule RevixWeb.OAuthTokenController do
  @moduledoc """
  The OAuth endpoints apps call directly: token (RFC 6749), revocation
  (RFC 7009) and server metadata (RFC 8414). Token and revocation requests
  are rate limited per client IP and answer errors as RFC 6749 JSON.
  """
  use RevixWeb, :controller

  alias Revix.AppAuth
  alias Revix.RateLimiter
  alias RevixWeb.{CanonicalRoutes, ClientIp}

  @limit 30
  @window :timer.minutes(1)

  plug :rate_limit when action in [:token, :revoke]

  def token(conn, %{"grant_type" => "authorization_code"} = params),
    do: params |> AppAuth.exchange_code() |> token_response(conn)

  def token(conn, %{"grant_type" => "refresh_token"} = params),
    do: params |> AppAuth.refresh_tokens() |> token_response(conn)

  def token(conn, _params), do: oauth_error(conn, 400, :unsupported_grant_type)

  def revoke(conn, params), do: params |> AppAuth.revoke_token() |> revoked(conn)

  def metadata(conn, _params) do
    json(conn, %{
      issuer: RevixWeb.Endpoint.url(),
      authorization_endpoint: CanonicalRoutes.oauth_url(:authorize),
      token_endpoint: CanonicalRoutes.oauth_url(:token),
      revocation_endpoint: CanonicalRoutes.oauth_url(:revoke),
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      code_challenge_methods_supported: ["S256"],
      token_endpoint_auth_methods_supported: ["none"],
      revocation_endpoint_auth_methods_supported: ["none"],
      scopes_supported: AppAuth.scopes()
    })
  end

  defp token_response({:ok, tokens}, conn), do: conn |> no_store() |> json(tokens)
  defp token_response({:error, reason}, conn), do: oauth_error(conn, 400, reason)

  defp revoked(:ok, conn), do: send_resp(conn, 200, "")
  defp revoked({:error, reason}, conn), do: oauth_error(conn, 400, reason)

  defp oauth_error(conn, status, reason) do
    conn
    |> no_store()
    |> put_status(status)
    |> json(%{error: reason})
  end

  # RFC 6749 §5.1: token responses must not be cached.
  defp no_store(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("pragma", "no-cache")
  end

  defp rate_limit(conn, _opts) do
    {:oauth, ClientIp.get(conn)}
    |> RateLimiter.hit(@limit, @window)
    |> within_limit(conn)
  end

  defp within_limit(:ok, conn), do: conn

  defp within_limit({:error, :rate_limited}, conn),
    do: conn |> oauth_error(429, :rate_limited) |> halt()
end
