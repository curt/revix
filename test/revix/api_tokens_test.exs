defmodule Revix.ApiTokensTest do
  use Revix.DataCase, async: true

  import Revix.ApiTokensFixtures
  import Revix.PeopleFixtures

  alias Revix.ApiTokens
  alias Revix.ApiTokens.ApiToken
  alias Revix.People
  alias Revix.Repo

  @now ~U[2026-12-06 12:00:00Z]

  setup do
    %{scope: owner_scope_fixture()}
  end

  describe "change_token/1" do
    test "validates the name and lifetime" do
      changeset = ApiTokens.change_token(%{"name" => " ", "expires_in_days" => "0"})

      refute changeset.valid?
      assert %{name: ["can't be blank"], expires_in_days: [_]} = errors_on(changeset)
    end

    test "defaults to 30 days" do
      assert Ecto.Changeset.get_field(ApiTokens.change_token(), :expires_in_days) == 30
    end
  end

  describe "create_token/3" do
    test "stores only a hash of the token and returns the token once", %{scope: scope} do
      assert {:ok, %ApiToken{} = token, "rvx_" <> _ = plain} =
               ApiTokens.create_token(scope, %{"name" => " Laptop ", "expires_in_days" => "7"},
                 now: @now
               )

      stored = Repo.get!(ApiToken, token.id)
      assert stored.name == "Laptop"
      assert stored.person_id == scope.person.id
      assert stored.scopes == ["import"]
      assert stored.token_hash == :crypto.hash(:sha256, plain)
      assert stored.expires_at == ~U[2026-12-13 12:00:00Z]
      assert stored.last_used_at == nil
      assert stored.revoked_at == nil
    end

    test "makes a different token each time", %{scope: scope} do
      {_, first} = api_token_fixture(scope)
      {_, second} = api_token_fixture(scope)

      refute first == second
      assert byte_size(first) == byte_size("rvx_") + 43
    end

    test "allows tokens up to a year", %{scope: scope} do
      assert {:ok, _, _} =
               ApiTokens.create_token(scope, %{"name" => "A", "expires_in_days" => 365})

      assert {:error, changeset} =
               ApiTokens.create_token(scope, %{"name" => "B", "expires_in_days" => 366})

      assert %{expires_in_days: [_]} = errors_on(changeset)
    end

    test "returns the changeset when invalid", %{scope: scope} do
      assert {:error, %Ecto.Changeset{} = changeset} =
               ApiTokens.create_token(scope, %{"name" => "", "expires_in_days" => 30})

      assert %{name: ["can't be blank"]} = errors_on(changeset)
      assert Repo.aggregate(ApiToken, :count) == 0
    end

    test "is refused for anyone but the owner" do
      scope = person_scope_fixture()

      assert {:error, :forbidden} =
               ApiTokens.create_token(scope, %{"name" => "X", "expires_in_days" => 30})

      assert Repo.aggregate(ApiToken, :count) == 0
    end
  end

  describe "create_token_from_session/2" do
    defp session_token(scope, minutes_ago, seconds_ago) do
      ago = DateTime.add(DateTime.utc_now(:second), -(minutes_ago * 60 + seconds_ago))
      People.generate_person_session_token(%{scope.person | authenticated_at: ago})
    end

    test "is refused without a session" do
      assert {:error, :forbidden} = ApiTokens.create_token_from_session(nil, %{"name" => "A"})
    end

    test "needs sign-in within the last ten minutes", %{scope: scope} do
      assert {:ok, _, _} =
               scope
               |> session_token(9, 30)
               |> ApiTokens.create_token_from_session(%{"name" => "A"})

      assert {:error, :reauthenticate} =
               scope
               |> session_token(10, 30)
               |> ApiTokens.create_token_from_session(%{"name" => "B"})
    end
  end

  describe "verify_token/3" do
    test "returns the token and its owner, and records the use", %{scope: scope} do
      {token, plain} = api_token_fixture(scope, %{}, now: @now)
      later = DateTime.add(@now, 3600)

      assert {:ok, %ApiToken{id: id}, person} =
               ApiTokens.verify_token(plain, "import", now: later)

      assert id == token.id
      assert person.id == scope.person.id
      assert Repo.get!(ApiToken, token.id).last_used_at == later
    end

    test "rejects an unknown token", %{scope: scope} do
      api_token_fixture(scope)

      assert {:error, :invalid} = ApiTokens.verify_token("rvx_nope", "import")
    end

    test "rejects a missing token" do
      assert {:error, :invalid} = ApiTokens.verify_token(nil, "import")
    end

    test "rejects a revoked token", %{scope: scope} do
      {token, plain} = api_token_fixture(scope)
      {:ok, _} = ApiTokens.revoke_token(scope, token.id)

      assert {:error, :revoked} = ApiTokens.verify_token(plain, "import")
    end

    test "rejects a token at and after its expiry", %{scope: scope} do
      {_token, plain} = api_token_fixture(scope, %{"expires_in_days" => 1}, now: @now)
      expiry = DateTime.add(@now, 1, :day)

      assert {:ok, _, _} = ApiTokens.verify_token(plain, "import", now: DateTime.add(expiry, -1))
      assert {:error, :expired} = ApiTokens.verify_token(plain, "import", now: expiry)
    end

    test "rejects a scope the token doesn't have", %{scope: scope} do
      {_token, plain} = api_token_fixture(scope)

      assert {:error, :forbidden} = ApiTokens.verify_token(plain, "admin")
    end

    test "rejects a token whose person is no longer the owner", %{scope: scope} do
      {_token, plain} = api_token_fixture(scope)
      {:ok, demoted} = People.set_person_role(scope.person, :user)

      assert {:error, :revoked} = ApiTokens.verify_token(plain, "import")
      assert {:error, :forbidden} = ApiTokens.create_token(scope, %{"name" => "Stale owner"})

      {:ok, _} = People.set_person_role(demoted, :owner)
      assert {:error, :revoked} = ApiTokens.verify_token(plain, "import")
    end

    test "rejects a live token of a person who isn't the owner", %{scope: scope} do
      {_token, plain} = api_token_fixture(scope)

      # Skips set_person_role/2, which also revokes the token.
      scope.person |> Ecto.Changeset.change(role: :user) |> Repo.update!()

      assert {:error, :forbidden} = ApiTokens.verify_token(plain, "import")
    end

    test "demoting one owner leaves another's tokens alone", %{scope: scope} do
      {_token, plain} = api_token_fixture(scope)
      other = owner_scope_fixture()
      api_token_fixture(other)
      {:ok, _} = People.set_person_role(other.person, :user)

      assert {:ok, _, _} = ApiTokens.verify_token(plain, "import")
    end

    test "demotion keeps the time a token was already revoked", %{scope: scope} do
      {token, _plain} = api_token_fixture(scope)
      {:ok, _} = ApiTokens.revoke_token(scope, token.id, now: @now)
      {:ok, _} = People.set_person_role(scope.person, :user)

      assert Repo.get!(ApiToken, token.id).revoked_at == @now
    end

    test "keeps the tokens of a person who stays the owner", %{scope: scope} do
      {_token, plain} = api_token_fixture(scope)
      {:ok, _} = People.set_person_role(scope.person, :owner)

      assert {:ok, _, _} = ApiTokens.verify_token(plain, "import")
    end

    test "a deleted person's tokens are deleted with them", %{scope: scope} do
      {token, plain} = api_token_fixture(scope)
      {other, _} = api_token_fixture(owner_scope_fixture())

      Repo.delete!(scope.person)

      assert Repo.get(ApiToken, token.id) == nil
      assert Repo.get(ApiToken, other.id)
      assert {:error, :invalid} = ApiTokens.verify_token(plain, "import")
    end

    test "doesn't record a rejected use", %{scope: scope} do
      {token, plain} = api_token_fixture(scope)

      assert {:error, :forbidden} = ApiTokens.verify_token(plain, "admin")
      assert Repo.get!(ApiToken, token.id).last_used_at == nil
    end
  end

  describe "list_tokens/1" do
    test "lists the person's own tokens, newest first", %{scope: scope} do
      {older, _} = api_token_fixture(scope, %{"name" => "Older"}, now: @now)
      {newer, _} = api_token_fixture(scope, %{"name" => "Newer"}, now: DateTime.add(@now, 60))
      api_token_fixture(owner_scope_fixture())

      assert Enum.map(ApiTokens.list_tokens(scope), & &1.id) == [newer.id, older.id]
    end
  end

  describe "revoke_token/3" do
    test "marks the token revoked", %{scope: scope} do
      {token, _} = api_token_fixture(scope)

      assert {:ok, %ApiToken{revoked_at: @now}} =
               ApiTokens.revoke_token(scope, token.id, now: @now)

      assert Repo.get!(ApiToken, token.id).revoked_at == @now
    end

    test "keeps the first revocation time", %{scope: scope} do
      {token, _} = api_token_fixture(scope)
      {:ok, _} = ApiTokens.revoke_token(scope, token.id, now: @now)

      assert {:ok, %ApiToken{revoked_at: @now}} =
               ApiTokens.revoke_token(scope, token.id, now: DateTime.add(@now, 60))
    end

    test "can't revoke someone else's token", %{scope: scope} do
      {token, _} = api_token_fixture(owner_scope_fixture())

      assert {:error, :not_found} = ApiTokens.revoke_token(scope, token.id)
      assert Repo.get!(ApiToken, token.id).revoked_at == nil
    end

    test "reports a token that doesn't exist", %{scope: scope} do
      assert {:error, :not_found} = ApiTokens.revoke_token(scope, "11111111111")
    end
  end
end
