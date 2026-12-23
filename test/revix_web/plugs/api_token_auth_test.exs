defmodule RevixWeb.Plugs.ApiTokenAuthTest do
  use RevixWeb.ConnCase, async: true

  import Revix.ApiTokensFixtures

  alias Revix.ApiTokens
  alias Revix.People
  alias Revix.People.Scope
  alias Revix.RateLimiter
  alias RevixWeb.Plugs.ApiTokenAuth

  setup do
    table = :"api_token_auth_test_#{System.unique_integer([:positive])}"
    start_supervised!({RateLimiter, table: table, sweep_every: :never, name: table})
    %{scope: owner_scope_fixture(), table: table}
  end

  defp call(conn, table, opts \\ []) do
    opts = Keyword.merge([limit: 5, window_ms: 60_000, rate_limiter: [table: table]], opts)
    ApiTokenAuth.call(conn, ApiTokenAuth.init(opts))
  end

  defp bearer(conn, plain), do: put_req_header(conn, "authorization", "Bearer " <> plain)

  test "assigns the owner's scope and the token for a valid token", %{
    conn: conn,
    scope: scope,
    table: table
  } do
    {token, plain} = api_token_fixture(scope)

    conn = conn |> bearer(plain) |> call(table)

    refute conn.halted
    assert %Scope{role: :owner, person: %{id: person_id}} = conn.assigns.current_scope
    assert person_id == scope.person.id
    assert conn.assigns.api_token.id == token.id
  end

  test "accepts the scheme in any case", %{conn: conn, scope: scope, table: table} do
    {_token, plain} = api_token_fixture(scope)

    conn = conn |> put_req_header("authorization", "bearer " <> plain) |> call(table)

    refute conn.halted
  end

  test "ignores extra spaces around the token", %{conn: conn, scope: scope, table: table} do
    {_token, plain} = api_token_fixture(scope)

    refute (conn |> bearer(" #{plain} ") |> call(table)).halted
  end

  test "defaults to the import scope and 120 requests a minute, unless told otherwise" do
    assert Enum.sort(ApiTokenAuth.init([])) ==
             [limit: 120, rate_limiter: [], scope: "import", window_ms: 60_000]

    given = [limit: 1, rate_limiter: [table: :t], scope: "other", window_ms: 5]
    assert Enum.sort(ApiTokenAuth.init(given)) == given
  end

  test "rejects a request with no token", %{conn: conn, table: table} do
    conn = call(conn, table)

    assert conn.halted
    assert json_response(conn, 401) == %{"error" => "invalid_token"}
  end

  test "rejects another authorization scheme", %{conn: conn, scope: scope, table: table} do
    {_token, plain} = api_token_fixture(scope)

    conn = conn |> put_req_header("authorization", "Basic " <> plain) |> call(table)

    assert json_response(conn, 401) == %{"error" => "invalid_token"}
  end

  test "rejects an unknown token", %{conn: conn, table: table} do
    conn = conn |> bearer("rvx_nope") |> call(table)

    assert conn.halted
    assert json_response(conn, 401) == %{"error" => "invalid_token"}
  end

  test "refuses a revoked token", %{conn: conn, scope: scope, table: table} do
    {token, plain} = api_token_fixture(scope)
    {:ok, _} = ApiTokens.revoke_token(scope, token.id)

    conn = conn |> bearer(plain) |> call(table)

    assert conn.halted
    assert json_response(conn, 403) == %{"error" => "revoked"}
  end

  test "refuses an expired token", %{conn: conn, scope: scope, table: table} do
    {_token, plain} =
      api_token_fixture(scope, %{"expires_in_days" => 1},
        now: DateTime.add(DateTime.utc_now(:second), -2, :day)
      )

    conn = conn |> bearer(plain) |> call(table)

    assert json_response(conn, 403) == %{"error" => "expired"}
  end

  test "refuses a token whose person is no longer the owner", %{
    conn: conn,
    scope: scope,
    table: table
  } do
    {_token, plain} = api_token_fixture(scope)
    {:ok, _} = People.set_person_role(scope.person, :user)

    conn = conn |> bearer(plain) |> call(table)

    assert json_response(conn, 403) == %{"error" => "revoked"}
  end

  test "limits requests per client, valid or not", %{conn: conn, scope: scope, table: table} do
    {_token, plain} = api_token_fixture(scope)

    for _ <- 1..2 do
      allowed = conn |> bearer(plain) |> call(table, limit: 3)
      refute allowed.halted
    end

    rejected = conn |> bearer("rvx_nope") |> call(table, limit: 3)
    assert json_response(rejected, 401)

    conn = conn |> bearer(plain) |> call(table, limit: 3)

    assert conn.halted
    assert json_response(conn, 429) == %{"error" => "rate_limited"}
  end

  test "the router does not charge a request already checked before parsing", %{
    scope: scope,
    table: table
  } do
    {_token, plain} = api_token_fixture(scope)
    conn = build_conn(:put, "/api/import/places/PLACE111111") |> bearer(plain)
    opts = [limit: 1, rate_limiter: [table: table, now: 0]]
    checked = ApiTokenAuth.before_parsing(conn, opts)

    refute checked.halted
    refute ApiTokenAuth.call(checked, ApiTokenAuth.init(opts)).halted
    assert ApiTokenAuth.before_parsing(conn, opts).status == 429
  end

  test "counts each client separately", %{conn: conn, scope: scope, table: table} do
    {_token, plain} = api_token_fixture(scope)
    limited = conn |> bearer(plain) |> call(table, limit: 1)
    refute limited.halted
    assert (conn |> bearer(plain) |> call(table, limit: 1)).halted

    other = %{conn | remote_ip: {203, 0, 113, 7}} |> bearer(plain) |> call(table, limit: 1)

    refute other.halted
  end
end
