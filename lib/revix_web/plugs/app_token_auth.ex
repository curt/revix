defmodule RevixWeb.Plugs.AppTokenAuth do
  @moduledoc """
  Authenticates app API requests by an OAuth access token (`Revix.AppAuth`)
  and rate limits them per grant.

  A valid token with the `:scope` option's scope (default `"read"`) assigns
  `current_scope` for its person and `app_grant`. Anything else halts with an
  RFC 6750 error: 401 `invalid_token` for a missing, unknown, revoked or
  expired token, so the app knows to refresh or sign in again, and 403
  `insufficient_scope` for a token without the scope. Past the limit, 429
  `rate_limited`.

  Options: `:limit` and `:window_ms` (default 120 requests a minute),
  `:bucket` (what the limit counts, default `:app_api`), and `:rate_limiter`
  (options for `Revix.RateLimiter.hit/4`).
  """
  @behaviour Plug

  import Plug.Conn

  alias Revix.AppAuth
  alias Revix.People.Scope
  alias Revix.RateLimiter
  alias RevixWeb.BearerToken

  @impl true
  def init(opts) do
    opts
    |> Keyword.put_new(:scope, "read")
    |> Keyword.put_new(:limit, 120)
    |> Keyword.put_new(:window_ms, :timer.minutes(1))
    |> Keyword.put_new(:bucket, :app_api)
    |> Keyword.put_new(:rate_limiter, [])
  end

  @doc """
  Checks photo uploads, which need `"write"`, before `Plug.Parsers` reads
  their large bodies. They also have their own limit, `:images_per_minute`
  in this module's config (default 30). Other requests pass untouched.
  """
  def before_parsing(%Plug.Conn{path_info: ["api", "v1", "images"]} = conn, opts),
    do: conn |> call(init(Keyword.put(opts, :scope, "write"))) |> limit_images()

  def before_parsing(conn, _opts), do: conn

  defp limit_images(%Plug.Conn{halted: true} = conn), do: conn

  defp limit_images(conn) do
    per_minute =
      Application.get_env(:revix, __MODULE__, []) |> Keyword.get(:images_per_minute, 30)

    rate_limit(conn, bucket: :app_images, limit: per_minute, window_ms: :timer.minutes(1))
  end

  @impl true
  def call(%Plug.Conn{private: %{app_token_verified: true}} = conn, _opts), do: conn

  def call(conn, opts) do
    conn
    |> BearerToken.get()
    |> authenticate(conn, opts[:scope])
    |> limited(opts)
  end

  @doc """
  Counts an authenticated request against its grant's `:bucket`; halts with
  429 past `:limit` per `:window_ms`. Takes the options `init/1` does.
  """
  def rate_limit(%Plug.Conn{assigns: %{app_grant: grant}} = conn, opts) do
    {Keyword.fetch!(opts, :bucket), grant.id}
    |> RateLimiter.hit(opts[:limit], opts[:window_ms], Keyword.get(opts, :rate_limiter, []))
    |> rate_limited(conn)
  end

  defp limited(%Plug.Conn{halted: true} = conn, _opts), do: conn
  defp limited(conn, opts), do: conn |> rate_limit(opts) |> verified()

  defp verified(%Plug.Conn{halted: true} = conn), do: conn
  defp verified(conn), do: put_private(conn, :app_token_verified, true)

  defp rate_limited(:ok, conn), do: conn
  defp rate_limited({:error, :rate_limited}, conn), do: deny(conn, 429, "rate_limited")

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

  defp deny(conn, status, error) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{error: error}))
    |> halt()
  end

  defp deny(conn, status, error, challenge) do
    conn
    |> put_resp_header("www-authenticate", challenge(challenge))
    |> deny(status, error)
  end

  defp challenge(params) do
    [realm: "revix"]
    |> Kernel.++(params)
    |> Enum.map_join(", ", fn {key, value} -> ~s(#{key}="#{value}") end)
    |> then(&("Bearer " <> &1))
  end
end
