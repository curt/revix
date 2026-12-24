defmodule RevixWeb.Plugs.AppTokenAuthTest do
  use RevixWeb.ConnCase, async: true

  import Revix.AppAuthFixtures
  import Revix.PeopleFixtures

  alias Revix.AppAuth
  alias Revix.People.Scope
  alias RevixWeb.Plugs.AppTokenAuth

  setup do
    %{scope: person_scope_fixture()}
  end

  defp call(conn, opts \\ []), do: AppTokenAuth.call(conn, AppTokenAuth.init(opts))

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
end
