defmodule RevixWeb.ApiTokensLiveTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.ApiTokensFixtures
  import Revix.PeopleFixtures

  alias Revix.ApiTokens

  test "redirects a non-owner home", %{conn: conn} do
    conn = log_in_person(conn, person_fixture())

    assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/settings/tokens")
    assert flash["error"] == "You do not have permission to access this page."
  end

  test "requires a recent sign-in to issue a token", %{conn: conn} do
    scope = owner_scope_fixture()
    earlier = DateTime.utc_now(:second) |> DateTime.add(-15, :minute)
    conn = log_in_person(conn, scope.person, token_authenticated_at: earlier)
    {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

    assert {:error, {:redirect, %{to: path}}} =
             lv
             |> form("#token-form", api_token: %{name: "Stale sign-in"})
             |> render_submit()

    assert URI.decode(path) == "/people/signin?return_to=/settings/tokens"
    assert ApiTokens.list_tokens(scope) == []
  end

  test "a demoted owner cannot issue a token from an open settings page", %{conn: conn} do
    scope = owner_scope_fixture()
    {:ok, lv, _html} = conn |> log_in_person(scope.person) |> live(~p"/settings/tokens")
    {:ok, _} = Revix.People.set_person_role(scope.person, :user)

    assert {:error, {:redirect, %{to: "/"}}} =
             lv
             |> form("#token-form", api_token: %{name: "Stale owner"})
             |> render_submit()

    assert ApiTokens.list_tokens(scope) == []
  end

  test "an open settings page cannot issue a token after its session is revoked", %{conn: conn} do
    scope = owner_scope_fixture()
    conn = log_in_person(conn, scope.person)
    {:ok, lv, _html} = live(conn, ~p"/settings/tokens")
    conn |> Plug.Conn.get_session(:person_token) |> Revix.People.delete_person_session_token()

    assert {:error, {:redirect, %{to: "/"}}} =
             lv
             |> form("#token-form", api_token: %{name: "Revoked session"})
             |> render_submit()

    assert ApiTokens.list_tokens(scope) == []
  end

  describe "as the owner" do
    setup %{conn: conn} do
      scope = owner_scope_fixture()
      %{conn: log_in_person(conn, scope.person), scope: scope}
    end

    test "shows an empty state when there are no tokens", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      assert has_element?(lv, "#token-form")
      assert has_element?(lv, "#tokens-empty")
      refute has_element?(lv, "#tokens li")
      refute has_element?(lv, "#new-token")
    end

    test "lists the owner's tokens, not others'", %{conn: conn, scope: scope} do
      {mine, _} = api_token_fixture(scope, %{"name" => "Laptop"})
      {theirs, _} = api_token_fixture(owner_scope_fixture(), %{"name" => "Other"})

      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      assert has_element?(lv, "#token-#{mine.id}", "Laptop")
      assert has_element?(lv, "#token-#{mine.id}", "Never used")
      refute has_element?(lv, "#token-#{theirs.id}")
      refute has_element?(lv, "#tokens-empty")
    end

    test "creates a token and shows it once", %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      lv
      |> form("#token-form", api_token: %{name: "Import run", expires_in_days: "7"})
      |> render_submit()

      assert [token] = ApiTokens.list_tokens(scope)
      assert token.name == "Import run"
      assert has_element?(lv, "#token-#{token.id}", "Import run")

      plain = lv |> element("#new-token-value") |> render() |> token_text()
      assert {:ok, %{id: id}, _person} = ApiTokens.verify_token(plain, "import")
      assert id == token.id

      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")
      refute has_element?(lv, "#new-token")
    end

    test "shows errors for an invalid token and creates nothing", %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      html =
        lv
        |> form("#token-form", api_token: %{name: "", expires_in_days: "400"})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert html =~ "must be less than or equal to 365"
      assert ApiTokens.list_tokens(scope) == []
      refute has_element?(lv, "#new-token")
    end

    test "validates as the owner types", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      html =
        lv
        |> form("#token-form", api_token: %{name: "", expires_in_days: "0"})
        |> render_change()

      assert html =~ "must be greater than 0"
    end

    test "revokes a token after confirming", %{conn: conn, scope: scope} do
      {token, plain} = api_token_fixture(scope)
      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      lv |> element("#revoke-token-#{token.id}") |> render_click()
      assert has_element?(lv, "#revoke-token-modal", token.name)

      lv |> element("#revoke-token-modal button", "Revoke") |> render_click()

      assert {:error, :revoked} = ApiTokens.verify_token(plain, "import")
      assert has_element?(lv, "#token-#{token.id} [data-revoked]")
      refute has_element?(lv, "#revoke-token-#{token.id}")
    end

    test "cancelling leaves the token working", %{conn: conn, scope: scope} do
      {token, plain} = api_token_fixture(scope)
      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      lv |> element("#revoke-token-#{token.id}") |> render_click()
      lv |> element("#revoke-token-modal button", "Cancel") |> render_click()

      assert {:ok, _, _} = ApiTokens.verify_token(plain, "import")
      refute has_element?(lv, "#token-#{token.id} [data-revoked]")
    end

    test "a stray confirm with nothing pending changes nothing", %{conn: conn, scope: scope} do
      {_token, plain} = api_token_fixture(scope)
      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      render_click(lv, "confirm_revoke", %{})

      assert {:ok, _, _} = ApiTokens.verify_token(plain, "import")
    end

    test "marks expired tokens", %{conn: conn, scope: scope} do
      {token, _} =
        api_token_fixture(scope, %{"expires_in_days" => 1},
          now: DateTime.add(DateTime.utc_now(:second), -2, :day)
        )

      {:ok, lv, _html} = live(conn, ~p"/settings/tokens")

      assert has_element?(lv, "#token-#{token.id} [data-expired]")
    end
  end

  defp token_text(html) do
    html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.trim()
  end
end
