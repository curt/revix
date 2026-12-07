defmodule RevixWeb.Plugs.ApiTokenAuth do
  @moduledoc """
  Authenticates import API requests by bearer token.

  Requests are rate limited per client IP before the token is checked, so
  guessing tokens is slowed as much as using one. A valid token assigns
  `current_scope` for its owner and `api_token`; anything else halts with a
  JSON error: 401 for a missing or unknown token, 403 for one that is
  revoked, expired, or lacks the scope, and 429 past the rate limit.

  Options: `:scope` (default `"import"`), `:limit` and `:window_ms` (default
  120 requests a minute), and `:rate_limiter` (options for
  `Revix.RateLimiter.hit/4`).
  """
  @behaviour Plug

  import Plug.Conn

  alias Revix.ApiTokens
  alias Revix.People.Scope
  alias Revix.RateLimiter
  alias RevixWeb.ClientIp

  @impl true
  def init(opts) do
    opts
    |> Keyword.put_new(:scope, "import")
    |> Keyword.put_new(:limit, 120)
    |> Keyword.put_new(:window_ms, :timer.minutes(1))
    |> Keyword.put_new(:rate_limiter, [])
  end

  # Match before Plug.Parsers, including POST requests using method override.
  def before_parsing(%Plug.Conn{path_info: ["api", "import" | _]} = conn, opts),
    do: call(conn, init(opts))

  def before_parsing(conn, _opts), do: conn

  @impl true
  def call(%Plug.Conn{private: %{import_token_verified: true}} = conn, _opts), do: conn

  def call(conn, opts) do
    {:import_api, ClientIp.get(conn)}
    |> RateLimiter.hit(opts[:limit], opts[:window_ms], opts[:rate_limiter])
    |> authenticate(conn, opts[:scope])
  end

  defp authenticate(:ok, conn, scope) do
    conn
    |> bearer_token()
    |> ApiTokens.verify_token(scope)
    |> authenticated(conn)
  end

  defp authenticate({:error, :rate_limited}, conn, _scope), do: deny(conn, 429, "rate_limited")

  defp bearer_token(conn) do
    conn
    |> get_req_header("authorization")
    |> List.first("")
    |> String.split(" ", parts: 2)
    |> token_from_header()
  end

  defp token_from_header([scheme, token]),
    do: if(String.downcase(scheme) == "bearer", do: String.trim(token))

  defp token_from_header(_parts), do: nil

  defp authenticated({:ok, token, person}, conn) do
    conn
    |> assign(:current_scope, Scope.for_person(person))
    |> assign(:api_token, token)
    |> put_private(:import_token_verified, true)
  end

  defp authenticated({:error, :invalid}, conn), do: deny(conn, 401, "invalid_token")
  defp authenticated({:error, reason}, conn), do: deny(conn, 403, Atom.to_string(reason))

  defp deny(conn, status, error) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{error: error}))
    |> halt()
  end
end
