defmodule Revix.AppAuthTest do
  use Revix.DataCase, async: true

  import Revix.AppAuthFixtures
  import Revix.PeopleFixtures

  alias Revix.AppAuth
  alias Revix.AppAuth.{AuthCode, Client, Grant}
  alias Revix.Repo

  @now ~U[2026-12-15 12:00:00Z]

  setup do
    %{scope: person_scope_fixture()}
  end

  defp hash(plain), do: :crypto.hash(:sha256, plain)

  describe "validate_authorization/1" do
    test "accepts a known client, its redirect URI, scopes and an S256 challenge" do
      assert {:ok, request} = AppAuth.validate_authorization(authorize_params())

      assert request == %{
               client: %Client{
                 id: "revix-ios",
                 name: "Revix for iOS",
                 redirect_uris: ["revix://oauth/callback"]
               },
               redirect_uri: "revix://oauth/callback",
               scopes: ["read", "write"],
               code_challenge: code_challenge(),
               state: "xyz"
             }
    end

    test "dedupes scopes, keeps known order and allows no state" do
      params = authorize_params(%{"scope" => "write  read write"}) |> Map.delete("state")

      assert {:ok, %{scopes: ["read", "write"], state: nil}} =
               AppAuth.validate_authorization(params)
    end

    test "rejects an unknown client before anything else" do
      params = authorize_params(%{"client_id" => "other", "redirect_uri" => "https://evil"})
      assert AppAuth.validate_authorization(params) == {:error, :invalid_client}
    end

    test "rejects a redirect URI the client didn't register" do
      for uri <- ["revix://oauth/callback/", "https://evil.example/cb", nil] do
        params = authorize_params(%{"redirect_uri" => uri, "response_type" => "token"})
        assert AppAuth.validate_authorization(params) == {:error, :invalid_redirect_uri}
      end
    end

    test "rejects other response types" do
      params = authorize_params(%{"response_type" => "token"})
      assert AppAuth.validate_authorization(params) == {:error, :unsupported_response_type}
    end

    test "requires an S256 challenge" do
      for attrs <- [
            %{"code_challenge_method" => "plain"},
            %{"code_challenge_method" => nil},
            %{"code_challenge" => nil},
            %{"code_challenge" => String.duplicate("a", 42)},
            %{"code_challenge" => String.duplicate("a", 44)},
            %{"code_challenge" => String.duplicate("a", 42) <> "+"}
          ] do
        assert AppAuth.validate_authorization(authorize_params(attrs)) ==
                 {:error, :invalid_request},
               inspect(attrs)
      end
    end

    test "takes only a string for the state" do
      for state <- [["x"], %{"a" => "b"}] do
        assert AppAuth.validate_authorization(authorize_params(%{"state" => state})) ==
                 {:error, :invalid_request}
      end
    end

    test "requires known scopes" do
      for scope <- ["", "read admin", nil] do
        assert AppAuth.validate_authorization(authorize_params(%{"scope" => scope})) ==
                 {:error, :invalid_scope}
      end
    end
  end

  describe "create_code/3" do
    test "stores only a hash of a code that lasts a minute", %{scope: scope} do
      code = code_fixture(scope, %{"scope" => "read"}, now: @now)

      assert "rvxc_" <> _ = code
      assert byte_size(code) == byte_size("rvxc_") + 43
      stored = Repo.get_by!(AuthCode, code_hash: hash(code))
      assert stored.person_id == scope.person.id
      assert stored.client_id == "revix-ios"
      assert stored.redirect_uri == "revix://oauth/callback"
      assert stored.scopes == ["read"]
      assert stored.code_challenge == code_challenge()
      assert stored.expires_at == ~U[2026-12-15 12:01:00Z]
    end

    test "makes a different code each time", %{scope: scope} do
      refute code_fixture(scope) == code_fixture(scope)
    end
  end

  describe "exchange_code/2" do
    test "swaps a code and its verifier for tokens", %{scope: scope} do
      code = code_fixture(scope, %{}, now: @now)
      params = token_params(code, %{"device_name" => "  Curt's iPhone  "})

      assert {:ok, tokens} = AppAuth.exchange_code(params, now: DateTime.add(@now, 59))

      assert %{
               access_token: "rvxa_" <> _ = access,
               refresh_token: "rvxr_" <> _ = refresh,
               token_type: "Bearer",
               expires_in: 3600,
               scope: "read write"
             } = tokens

      assert map_size(tokens) == 5
      grant = Repo.get_by!(Grant, access_token_hash: hash(access))
      assert grant.refresh_token_hash == hash(refresh)
      assert grant.previous_refresh_token_hash == nil
      assert grant.person_id == scope.person.id
      assert grant.client_id == "revix-ios"
      assert grant.device_name == "Curt's iPhone"
      assert grant.scopes == ["read", "write"]
      assert grant.access_expires_at == ~U[2026-12-15 13:00:59Z]
      assert grant.refresh_expires_at == ~U[2027-02-13 12:00:59Z]
      assert grant.last_used_at == ~U[2026-12-15 12:00:59Z]
      assert grant.revoked_at == nil
    end

    test "names the device after the client when the app sends no name", %{scope: scope} do
      for name <- [nil, "   "] do
        params = scope |> code_fixture() |> token_params(%{"device_name" => name})
        {:ok, %{access_token: access}} = AppAuth.exchange_code(params)
        assert Repo.get_by!(Grant, access_token_hash: hash(access)).device_name == "Revix for iOS"
      end
    end

    test "shortens long device names", %{scope: scope} do
      params =
        scope |> code_fixture() |> token_params(%{"device_name" => String.duplicate("é", 101)})

      {:ok, %{access_token: access}} = AppAuth.exchange_code(params)

      assert Repo.get_by!(Grant, access_token_hash: hash(access)).device_name ==
               String.duplicate("é", 100)
    end

    test "rejects a NUL in the device name, keeping the code", %{scope: scope} do
      code = code_fixture(scope)

      assert AppAuth.exchange_code(token_params(code, %{"device_name" => "a\0b"})) ==
               {:error, :invalid_request}

      assert {:ok, _} = AppAuth.exchange_code(token_params(code))
    end

    test "works only once", %{scope: scope} do
      params = scope |> code_fixture() |> token_params()

      assert {:ok, _} = AppAuth.exchange_code(params)
      assert AppAuth.exchange_code(params) == {:error, :invalid_grant}
      assert Repo.aggregate(Grant, :count) == 1
    end

    test "rejects an expired code and uses it up", %{scope: scope} do
      params = scope |> code_fixture(%{}, now: @now) |> token_params()

      assert AppAuth.exchange_code(params, now: DateTime.add(@now, 60)) ==
               {:error, :invalid_grant}

      assert Repo.aggregate(AuthCode, :count) == 0
    end

    test "rejects a wrong verifier, client or redirect URI and uses the code up", %{
      scope: scope
    } do
      for attrs <- [
            %{"code_verifier" => String.duplicate("a", 43)},
            %{"client_id" => "revix-android"},
            %{"redirect_uri" => "revix://other"}
          ] do
        code = code_fixture(scope)
        assert AppAuth.exchange_code(token_params(code, attrs)) == {:error, :invalid_grant}
        assert AppAuth.exchange_code(token_params(code)) == {:error, :invalid_grant}
      end
    end

    test "rejects an unknown code" do
      assert AppAuth.exchange_code(token_params("rvxc_nope")) == {:error, :invalid_grant}
    end

    test "requires the code, verifier, client and redirect URI", %{scope: scope} do
      code = code_fixture(scope)

      for key <- ["code", "code_verifier", "client_id", "redirect_uri"] do
        params = code |> token_params() |> Map.delete(key)
        assert AppAuth.exchange_code(params) == {:error, :invalid_request}, key
      end

      assert {:ok, _} = AppAuth.exchange_code(token_params(code))
    end

    test "requires a well-formed verifier", %{scope: scope} do
      code = code_fixture(scope)
      short = String.slice(code_verifier(), 0, 42)

      assert AppAuth.exchange_code(token_params(code, %{"code_verifier" => short})) ==
               {:error, :invalid_request}

      long = String.duplicate("a", 129)

      assert AppAuth.exchange_code(token_params(code, %{"code_verifier" => long})) ==
               {:error, :invalid_request}
    end

    test "treats empty fields as missing", %{scope: scope} do
      params = scope |> code_fixture() |> token_params(%{"client_id" => ""})
      assert AppAuth.exchange_code(params) == {:error, :invalid_request}
    end
  end

  defp grant_for(access), do: Repo.get_by!(Grant, access_token_hash: hash(access))

  defp refresh_params(refresh, attrs \\ %{}),
    do: Enum.into(attrs, %{"refresh_token" => refresh, "client_id" => "revix-ios"})

  describe "refresh_tokens/2" do
    test "rotates both tokens and extends the refresh token", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      later = DateTime.add(@now, 30, :day)

      assert {:ok, second} =
               AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: later)

      assert %{token_type: "Bearer", expires_in: 3600, scope: "read write"} = second
      assert map_size(second) == 5
      refute second.access_token == first.access_token
      refute second.refresh_token == first.refresh_token
      grant = grant_for(second.access_token)
      assert grant.id == grant_for(second.access_token).id
      assert grant.refresh_token_hash == hash(second.refresh_token)
      assert grant.previous_refresh_token_hash == hash(first.refresh_token)
      assert grant.access_expires_at == ~U[2027-01-14 13:00:00Z]
      assert grant.refresh_expires_at == ~U[2027-03-15 12:00:00Z]
      assert grant.last_used_at == later
      assert grant.inserted_at == @now
      assert Repo.aggregate(Grant, :count) == 1

      assert AppAuth.verify_access_token(first.access_token, "read", now: later) ==
               {:error, :invalid}
    end

    test "revokes the grant when a replaced refresh token comes back late", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      {:ok, second} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)
      late = DateTime.add(@now, 61)

      assert AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: late) ==
               {:error, :invalid_grant}

      assert grant_for(second.access_token).revoked_at == late

      assert AppAuth.refresh_tokens(refresh_params(second.refresh_token), now: @now) ==
               {:error, :invalid_grant}
    end

    test "revokes on reuse when no rotation time is known", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      {:ok, second} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)

      second.access_token
      |> grant_for()
      |> Ecto.Changeset.change(refreshed_at: nil)
      |> Repo.update!()

      assert AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now) ==
               {:error, :invalid_grant}

      assert grant_for(second.access_token).revoked_at == @now
    end

    test "rotates again when a refresh is retried within a minute", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      {:ok, second} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)
      retry = DateTime.add(@now, 60)

      assert {:ok, third} =
               AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: retry)

      refute third.refresh_token in [first.refresh_token, second.refresh_token]
      grant = grant_for(third.access_token)
      assert grant.revoked_at == nil
      assert grant.refresh_token_hash == hash(third.refresh_token)
      assert grant.previous_refresh_token_hash == hash(first.refresh_token)
      assert grant.refreshed_at == @now

      assert {:ok, _} = AppAuth.refresh_tokens(refresh_params(third.refresh_token), now: retry)
    end

    test "revokes the grant when a token a retry superseded comes back", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)

      [second, third, fourth] =
        for _ <- 1..3 do
          {:ok, tokens} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)
          tokens
        end

      {:ok, fifth} = AppAuth.refresh_tokens(refresh_params(fourth.refresh_token), now: @now)

      for superseded <- [second, third] do
        fifth.access_token
        |> grant_for()
        |> Ecto.Changeset.change(revoked_at: nil)
        |> Repo.update!()

        assert AppAuth.refresh_tokens(refresh_params(superseded.refresh_token), now: @now) ==
                 {:error, :invalid_grant}

        assert grant_for(fifth.access_token).revoked_at == @now
      end
    end

    test "a retry doesn't restart the minute", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      {:ok, _second} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)

      {:ok, third} =
        AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: DateTime.add(@now, 50))

      late = DateTime.add(@now, 61)

      assert AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: late) ==
               {:error, :invalid_grant}

      assert grant_for(third.access_token).revoked_at == late
    end

    test "a retry needs the same client and a live grant", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      {:ok, second} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)

      assert AppAuth.refresh_tokens(
               refresh_params(first.refresh_token, %{"client_id" => "revix-android"}),
               now: @now
             ) == {:error, :invalid_grant}

      {:ok, _} = AppAuth.revoke_grant(scope, grant_for(second.access_token).id)

      assert AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now) ==
               {:error, :invalid_grant}
    end

    test "rejects an expired refresh token", %{scope: scope} do
      %{refresh_token: refresh} = grant_fixture(scope, %{}, now: @now)

      assert AppAuth.refresh_tokens(refresh_params(refresh),
               now: DateTime.add(@now, 60, :day)
             ) == {:error, :invalid_grant}

      assert {:ok, _} =
               AppAuth.refresh_tokens(refresh_params(refresh),
                 now: DateTime.add(@now, 60 * 86_400 - 1)
               )
    end

    test "rejects a revoked grant's refresh token", %{scope: scope} do
      %{access_token: access, refresh_token: refresh} = grant_fixture(scope)
      {:ok, _} = AppAuth.revoke_grant(scope, grant_for(access).id)

      assert AppAuth.refresh_tokens(refresh_params(refresh)) == {:error, :invalid_grant}
    end

    test "rejects another client and leaves the grant alone", %{scope: scope} do
      %{refresh_token: refresh} = grant_fixture(scope)

      assert AppAuth.refresh_tokens(refresh_params(refresh, %{"client_id" => "revix-android"})) ==
               {:error, :invalid_grant}

      assert {:ok, _} = AppAuth.refresh_tokens(refresh_params(refresh))
    end

    test "an unknown token leaves other grants alone", %{scope: scope} do
      tokens = grant_fixture(scope)
      params = %{"refresh_token" => "unknown", "client_id" => "revix-ios"}

      assert {:error, :invalid_grant} = AppAuth.refresh_tokens(params)
      assert {:ok, _grant, _person} = AppAuth.verify_access_token(tokens.access_token, "read")
    end

    test "rejects an unknown token and requires the token and client" do
      assert AppAuth.refresh_tokens(refresh_params("rvxr_nope")) == {:error, :invalid_grant}

      assert AppAuth.refresh_tokens(%{"client_id" => "revix-ios"}) ==
               {:error, :invalid_request}

      assert AppAuth.refresh_tokens(%{"refresh_token" => "rvxr_x"}) ==
               {:error, :invalid_request}
    end
  end

  describe "verify_access_token/3" do
    test "returns the grant and person and records the use", %{scope: scope} do
      %{access_token: access} = grant_fixture(scope, %{}, now: @now)
      later = DateTime.add(@now, 3599)

      assert {:ok, %Grant{} = grant, person} =
               AppAuth.verify_access_token(access, "write", now: later)

      assert person.id == scope.person.id
      assert grant.id == grant_for(access).id
      assert grant.last_used_at == later
      assert grant_for(access).last_used_at == later
    end

    test "rejects an expired token", %{scope: scope} do
      %{access_token: access} = grant_fixture(scope, %{}, now: @now)

      assert AppAuth.verify_access_token(access, "read", now: DateTime.add(@now, 3600)) ==
               {:error, :expired}

      assert grant_for(access).last_used_at == @now
    end

    test "rejects a token without the scope", %{scope: scope} do
      %{access_token: access} = grant_fixture(scope, %{"scope" => "read"})

      assert AppAuth.verify_access_token(access, "write") == {:error, :insufficient_scope}
      assert {:ok, _, _} = AppAuth.verify_access_token(access, "read")
    end

    test "rejects a revoked, unknown or missing token", %{scope: scope} do
      %{access_token: access} = grant_fixture(scope)
      {:ok, _} = AppAuth.revoke_grant(scope, grant_for(access).id)

      assert AppAuth.verify_access_token(access, "read") == {:error, :invalid}
      assert AppAuth.verify_access_token("rvxa_nope", "read") == {:error, :invalid}
      assert AppAuth.verify_access_token(nil, "read") == {:error, :invalid}
    end
  end

  describe "revoke_token/2" do
    test "revokes the grant by its access or refresh token", %{scope: scope} do
      for key <- [:access_token, :refresh_token] do
        tokens = grant_fixture(scope)
        params = %{"token" => Map.fetch!(tokens, key), "client_id" => "revix-ios"}

        assert AppAuth.revoke_token(params, now: @now) == :ok
        assert grant_for(tokens.access_token).revoked_at == @now
      end
    end

    test "revokes the grant by the refresh token it replaced", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      {:ok, second} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)

      params = %{"token" => first.refresh_token, "client_id" => "revix-ios"}
      assert AppAuth.revoke_token(params, now: @now) == :ok
      assert grant_for(second.access_token).revoked_at == @now
    end

    test "revokes the grant by a superseded refresh token", %{scope: scope} do
      first = grant_fixture(scope, %{}, now: @now)
      {:ok, second} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)
      {:ok, third} = AppAuth.refresh_tokens(refresh_params(first.refresh_token), now: @now)

      params = %{"token" => second.refresh_token, "client_id" => "revix-ios"}
      assert AppAuth.revoke_token(params, now: @now) == :ok
      assert grant_for(third.access_token).revoked_at == @now
    end

    test "rejects a NUL in a field" do
      assert AppAuth.revoke_token(%{"token" => "rvxa_x", "client_id" => "a\0"}) ==
               {:error, :invalid_request}
    end

    test "ignores unknown tokens and other clients' tokens", %{scope: scope} do
      %{access_token: access} = grant_fixture(scope)

      assert AppAuth.revoke_token(%{"token" => "rvxa_nope", "client_id" => "revix-ios"}) == :ok

      assert AppAuth.revoke_token(%{"token" => access, "client_id" => "revix-android"}) == :ok
      assert grant_for(access).revoked_at == nil
    end

    test "keeps the first revocation time", %{scope: scope} do
      %{access_token: access} = grant_fixture(scope)
      params = %{"token" => access, "client_id" => "revix-ios"}

      :ok = AppAuth.revoke_token(params, now: @now)
      :ok = AppAuth.revoke_token(params, now: DateTime.add(@now, 5))

      assert grant_for(access).revoked_at == @now
    end

    test "requires the token and client" do
      assert AppAuth.revoke_token(%{"client_id" => "revix-ios"}) == {:error, :invalid_request}
      assert AppAuth.revoke_token(%{"token" => "rvxa_x"}) == {:error, :invalid_request}
    end
  end

  describe "list_grants/2" do
    test "lists the person's live grants, most recently used first", %{scope: scope} do
      older = grant_fixture(scope, %{}, now: @now)
      newer = grant_fixture(scope, %{}, now: DateTime.add(@now, 60))
      revoked = grant_fixture(scope, %{}, now: @now)
      {:ok, _} = AppAuth.revoke_grant(scope, grant_for(revoked.access_token).id)
      _expired = grant_fixture(scope, %{}, now: DateTime.add(@now, -60, :day))
      _other = grant_fixture(person_scope_fixture(), %{}, now: @now)

      assert Enum.map(AppAuth.list_grants(scope, now: DateTime.add(@now, 1, :day)), & &1.id) ==
               [grant_for(newer.access_token).id, grant_for(older.access_token).id]
    end

    test "drops a grant the moment its refresh token expires", %{scope: scope} do
      grant_fixture(scope, %{}, now: @now)

      assert [_] = AppAuth.list_grants(scope, now: DateTime.add(@now, 60 * 86_400 - 1))
      assert AppAuth.list_grants(scope, now: DateTime.add(@now, 60, :day)) == []
    end
  end

  describe "revoke_grant/3" do
    test "revokes one of the person's grants", %{scope: scope} do
      %{access_token: access} = grant_fixture(scope)
      id = grant_for(access).id

      assert {:ok, %Grant{id: ^id, revoked_at: @now}} =
               AppAuth.revoke_grant(scope, id, now: @now)

      assert {:ok, %Grant{revoked_at: @now}} =
               AppAuth.revoke_grant(scope, id, now: DateTime.add(@now, 5))
    end

    test "can't revoke someone else's grant", %{scope: scope} do
      %{access_token: access} = grant_fixture(person_scope_fixture())

      assert AppAuth.revoke_grant(scope, grant_for(access).id) == {:error, :not_found}
      assert grant_for(access).revoked_at == nil
    end
  end

  describe "revoke_person_grants/2" do
    test "revokes every live grant of the person", %{scope: scope} do
      first = grant_fixture(scope)
      second = grant_fixture(scope)
      other = grant_fixture(person_scope_fixture())

      assert AppAuth.revoke_person_grants(scope.person.id, now: @now) == 2

      assert grant_for(first.access_token).revoked_at == @now
      assert grant_for(second.access_token).revoked_at == @now
      assert grant_for(other.access_token).revoked_at == nil
      assert AppAuth.revoke_person_grants(scope.person.id) == 0
    end
  end

  test "deleting a person deletes their codes and grants", %{scope: scope} do
    code_fixture(scope)
    grant_fixture(scope)

    Repo.delete!(scope.person)

    assert Repo.aggregate(AuthCode, :count) == 0
    assert Repo.aggregate(Grant, :count) == 0
  end

  describe "purge_expired/1" do
    test "deletes expired codes and expired or revoked grants", %{scope: scope} do
      stale_code = code_fixture(scope, %{}, now: DateTime.add(@now, -60))
      live_code = code_fixture(scope, %{}, now: DateTime.add(@now, -59))
      expired = grant_fixture(scope, %{}, now: DateTime.add(@now, -60, :day))
      live = grant_fixture(scope, %{}, now: DateTime.add(@now, -60 * 86_400 + 1))
      revoked = grant_fixture(scope, %{}, now: @now)
      :ok = AppAuth.revoke_token(%{"token" => revoked.access_token, "client_id" => "revix-ios"})

      assert AppAuth.purge_expired(now: @now) == {:ok, 3}

      refute Repo.get_by(AuthCode, code_hash: hash(stale_code))
      assert Repo.get_by(AuthCode, code_hash: hash(live_code))
      refute Repo.get_by(Grant, access_token_hash: hash(expired.access_token))
      assert Repo.get_by(Grant, access_token_hash: hash(live.access_token))
      refute Repo.get_by(Grant, access_token_hash: hash(revoked.access_token))
    end
  end
end
