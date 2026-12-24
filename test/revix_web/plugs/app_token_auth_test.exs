defmodule RevixWeb.Plugs.AppTokenAuthTest do
  use RevixWeb.ConnCase, async: true

  import Revix.AppAuthFixtures
  import Revix.PeopleFixtures

  alias Revix.AppAuth
  alias Revix.People.Scope
  alias Revix.RateLimiter
  alias RevixWeb.Plugs.AppTokenAuth

  setup do
    table = :"app_token_auth_test_#{System.unique_integer([:positive])}"
    start_supervised!({RateLimiter, table: table, sweep_every: :never, name: table})
    %{scope: person_scope_fixture(), table: table}
  end

  defp call(conn, opts \\ []), do: AppTokenAuth.call(conn, AppTokenAuth.init(opts))

  defp limited(conn, table, opts \\ []),
    do: call(conn, Keyword.merge([limit: 2, rate_limiter: [table: table, now: 0]], opts))

  defp bearer(conn, plain), do: put_req_header(conn, "authorization", "Bearer " <> plain)

  test "assigns the person's scope and the grant for a valid token", %{conn: conn, scope: scope} do
    %{access_token: access} = grant_fixture(scope)
    [grant] = AppAuth.list_grants(scope)

    conn = conn |> bearer(access) |> call(scope: "write")

    refute conn.halted
    assert %Scope{person: %{id: person_id}} = conn.assigns.current_scope
    assert person_id == scope.person.id
    assert conn.assigns.app_grant.id == grant.id
  end

  test "needs read by default", %{conn: conn, scope: scope} do
    %{access_token: access} = grant_fixture(scope, %{"scope" => "read"})
    refute (conn |> bearer(access) |> call()).halted
  end

  test "asks for a token when there is none", %{conn: conn} do
    conn = call(conn)

    assert conn.halted
    assert json_response(conn, 401) == %{"error" => "invalid_token"}
    assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="revix")]
  end

  test "rejects an unknown, revoked or expired token", %{conn: conn, scope: scope} do
    %{access_token: revoked} = grant_fixture(scope)
    :ok = AppAuth.revoke_token(%{"token" => revoked, "client_id" => "revix-ios"})
    %{access_token: expired} = grant_fixture(scope, %{}, now: ~U[2026-01-01 00:00:00Z])

    for token <- ["rvxa_nope", revoked, expired] do
      conn = conn |> bearer(token) |> call()

      assert conn.halted
      assert json_response(conn, 401) == %{"error" => "invalid_token"}

      assert get_resp_header(conn, "www-authenticate") ==
               [~s(Bearer realm="revix", error="invalid_token")]
    end
  end

  test "rejects a token without the scope", %{conn: conn, scope: scope} do
    %{access_token: access} = grant_fixture(scope, %{"scope" => "read"})

    conn = conn |> bearer(access) |> call(scope: "write")

    assert conn.halted
    assert json_response(conn, 403) == %{"error" => "insufficient_scope"}

    assert get_resp_header(conn, "www-authenticate") ==
             [~s(Bearer realm="revix", error="insufficient_scope", scope="write")]
  end

  describe "rate limits" do
    test "default to 120 a minute per grant for the whole API" do
      opts = AppTokenAuth.init([])

      assert {opts[:limit], opts[:window_ms], opts[:bucket], opts[:rate_limiter]} ==
               {120, 60_000, :app_api, []}
    end

    test "a limited request isn't marked checked", %{conn: conn, scope: scope, table: table} do
      %{access_token: access} = grant_fixture(scope)
      conn = conn |> bearer(access) |> limited(table, limit: 0)

      assert conn.status == 429
      refute conn.private[:app_token_verified]
    end

    test "count each grant's requests", %{conn: conn, scope: scope, table: table} do
      %{access_token: access} = grant_fixture(scope)
      %{access_token: other} = grant_fixture(scope)

      for _ <- 1..2, do: refute((conn |> bearer(access) |> limited(table)).halted)
      refute (conn |> bearer(other) |> limited(table)).halted

      conn = conn |> bearer(access) |> limited(table)

      assert conn.halted
      assert json_response(conn, 429) == %{"error" => "rate_limited"}
    end

    test "start over each window", %{conn: conn, scope: scope, table: table} do
      %{access_token: access} = grant_fixture(scope)
      for _ <- 1..2, do: conn |> bearer(access) |> limited(table, window_ms: 1_000)

      later = [table: table, now: 1_000]

      refute (conn
              |> bearer(access)
              |> limited(table, window_ms: 1_000, rate_limiter: later)).halted
    end

    test "keep buckets apart", %{conn: conn, scope: scope, table: table} do
      %{access_token: access} = grant_fixture(scope)
      for _ <- 1..2, do: conn |> bearer(access) |> limited(table)

      refute (conn |> bearer(access) |> limited(table, bucket: :nearby)).halted
    end

    test "a separate limit for a checked request", %{conn: conn, scope: scope, table: table} do
      %{access_token: access} = grant_fixture(scope)
      checked = conn |> bearer(access) |> limited(table)
      opts = [bucket: :nearby, limit: 1, window_ms: 60_000, rate_limiter: [table: table, now: 0]]

      refute AppTokenAuth.rate_limit(checked, opts).halted

      assert json_response(AppTokenAuth.rate_limit(checked, opts), 429) == %{
               "error" => "rate_limited"
             }
    end
  end

  describe "before_parsing/2" do
    test "checks photo uploads for the write scope", %{conn: conn, scope: scope, table: table} do
      %{access_token: access} = grant_fixture(scope, %{"scope" => "read"})
      upload = %{conn | path_info: ["api", "v1", "images"]} |> bearer(access)

      conn = AppTokenAuth.before_parsing(upload, rate_limiter: [table: table])

      assert json_response(conn, 403) == %{"error" => "insufficient_scope"}
    end

    test "leaves other requests alone", %{conn: conn} do
      refute AppTokenAuth.before_parsing(%{conn | path_info: ["api", "v1", "checkins"]}, []).halted
    end

    test "a checked request isn't checked or counted again", %{
      conn: conn,
      scope: scope,
      table: table
    } do
      %{access_token: access} = grant_fixture(scope, %{"scope" => "write"})
      upload = %{conn | path_info: ["api", "v1", "images"]} |> bearer(access)
      opts = [limit: 1, rate_limiter: [table: table, now: 0]]

      checked = AppTokenAuth.before_parsing(upload, opts)

      refute checked.halted
      refute (checked |> delete_req_header("authorization") |> call(opts)).halted
    end
  end
end
