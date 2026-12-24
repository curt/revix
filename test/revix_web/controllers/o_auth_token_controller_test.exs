defmodule RevixWeb.OAuthTokenControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.AppAuthFixtures
  import Revix.PeopleFixtures

  alias Revix.AppAuth

  setup do
    %{scope: person_scope_fixture()}
  end

  defp from_new_ip(conn),
    do: %{conn | remote_ip: {10, 1, 0, rem(System.unique_integer([:positive]), 250) + 1}}

  describe "POST /oauth/token with an authorization code" do
    test "returns tokens that can't be cached", %{conn: conn, scope: scope} do
      params = scope |> code_fixture() |> token_params()

      conn = post(conn, ~p"/oauth/token", params)

      assert %{
               "access_token" => "rvxa_" <> _ = access,
               "refresh_token" => "rvxr_" <> _,
               "token_type" => "Bearer",
               "expires_in" => 3600,
               "scope" => "read write"
             } = json_response(conn, 200)

      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "pragma") == ["no-cache"]
      # The API pipeline: no browser session or page headers.
      assert get_resp_header(conn, "x-robots-tag") != []
      assert get_resp_header(conn, "content-security-policy") == []
      assert {:ok, _, _} = AppAuth.verify_access_token(access, "write")
    end

    test "answers a bad code with invalid_grant", %{conn: conn} do
      conn = post(conn, ~p"/oauth/token", token_params("rvxc_nope"))

      assert json_response(conn, 400) == %{"error" => "invalid_grant"}
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "answers missing fields with invalid_request", %{conn: conn, scope: scope} do
      params = scope |> code_fixture() |> token_params() |> Map.delete("code_verifier")

      assert json_response(post(conn, ~p"/oauth/token", params), 400) ==
               %{"error" => "invalid_request"}
    end
  end

  describe "POST /oauth/token with a refresh token" do
    test "rotates the tokens", %{conn: conn, scope: scope} do
      %{refresh_token: refresh} = grant_fixture(scope)

      conn =
        post(conn, ~p"/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh,
          "client_id" => "revix-ios"
        })

      assert %{"refresh_token" => "rvxr_" <> _ = new_refresh, "token_type" => "Bearer"} =
               json_response(conn, 200)

      refute new_refresh == refresh
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "answers a bad token with invalid_grant", %{conn: conn} do
      params = %{
        "grant_type" => "refresh_token",
        "refresh_token" => "rvxr_nope",
        "client_id" => "revix-ios"
      }

      assert json_response(post(conn, ~p"/oauth/token", params), 400) ==
               %{"error" => "invalid_grant"}
    end
  end

  test "rejects other grant types", %{conn: conn} do
    for type <- ["password", nil] do
      conn = post(conn, ~p"/oauth/token", %{"grant_type" => type, "client_id" => "revix-ios"})
      assert json_response(conn, 400) == %{"error" => "unsupported_grant_type"}
    end
  end

  test "limits token requests per client IP", %{conn: conn} do
    conn = from_new_ip(conn)

    for _ <- 1..30 do
      assert post(conn, ~p"/oauth/token", token_params("rvxc_nope")).status == 400
    end

    limited = post(conn, ~p"/oauth/token", token_params("rvxc_nope"))
    assert json_response(limited, 429) == %{"error" => "rate_limited"}
    assert post(from_new_ip(conn), ~p"/oauth/token", token_params("rvxc_nope")).status == 400
  end

  describe "POST /oauth/revoke" do
    test "revokes the token's grant", %{conn: conn, scope: scope} do
      %{access_token: access, refresh_token: refresh} = grant_fixture(scope)

      conn = post(conn, ~p"/oauth/revoke", %{"token" => refresh, "client_id" => "revix-ios"})

      assert response(conn, 200) == ""
      assert AppAuth.verify_access_token(access, "read") == {:error, :invalid}
    end

    test "succeeds for an unknown token", %{conn: conn} do
      conn = post(conn, ~p"/oauth/revoke", %{"token" => "nope", "client_id" => "revix-ios"})
      assert response(conn, 200) == ""
    end

    test "answers a missing token with invalid_request", %{conn: conn} do
      conn = post(conn, ~p"/oauth/revoke", %{"client_id" => "revix-ios"})
      assert json_response(conn, 400) == %{"error" => "invalid_request"}
    end

    test "is rate limited", %{conn: conn} do
      conn = from_new_ip(conn)
      for _ <- 1..30, do: post(conn, ~p"/oauth/revoke", %{"client_id" => "revix-ios"})

      assert json_response(post(conn, ~p"/oauth/revoke", %{}), 429) ==
               %{"error" => "rate_limited"}
    end
  end

  describe "GET /.well-known/oauth-authorization-server" do
    # A request outside the browser pipeline has no locale; the test process
    # does, so the request runs in a task.
    test "describes the endpoints", %{conn: conn} do
      base = RevixWeb.Endpoint.url()

      conn =
        fn -> get(conn, "/.well-known/oauth-authorization-server") end
        |> Task.async()
        |> Task.await()

      assert json_response(conn, 200) == %{
               "issuer" => base,
               "authorization_endpoint" => base <> "/oauth/authorize",
               "token_endpoint" => base <> "/oauth/token",
               "revocation_endpoint" => base <> "/oauth/revoke",
               "response_types_supported" => ["code"],
               "grant_types_supported" => ["authorization_code", "refresh_token"],
               "code_challenge_methods_supported" => ["S256"],
               "token_endpoint_auth_methods_supported" => ["none"],
               "revocation_endpoint_auth_methods_supported" => ["none"],
               "scopes_supported" => ["read", "write"]
             }
    end
  end
end
