defmodule RevixWeb.AppGrantsLiveTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.AppAuthFixtures
  import Revix.PeopleFixtures

  alias Revix.AppAuth
  alias Revix.People.Scope

  test "requires sign-in", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/people/signin"}}} = live(conn, ~p"/settings/apps")
  end

  describe "signed in" do
    setup %{conn: conn} do
      person = person_fixture()
      %{conn: log_in_person(conn, person), scope: Scope.for_person(person)}
    end

    test "says when no app is signed in", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/apps")

      assert has_element?(lv, "#app-grants-empty")
      refute has_element?(lv, "#app-grants li")
    end

    test "lists the person's signed-in apps", %{conn: conn, scope: scope} do
      grant_fixture(scope, %{"scope" => "read"}, now: ~U[2026-12-01 09:00:00Z])

      scope
      |> code_fixture()
      |> token_params(%{"device_name" => "Curt's iPhone"})
      |> AppAuth.exchange_code()

      grant_fixture(person_scope_fixture())

      {:ok, lv, _html} = live(conn, ~p"/settings/apps")
      [newer, older] = AppAuth.list_grants(scope)

      assert has_element?(lv, "#app-grant-#{newer.id}", "Curt's iPhone")
      assert has_element?(lv, "#app-grant-#{newer.id}", "Revix for iOS · read, write")
      assert has_element?(lv, "#app-grant-#{older.id}", "Revix for iOS · read")
      assert has_element?(lv, "#app-grant-#{older.id}", "last used Dec 1, 2026")

      assert lv
             |> element("#app-grants")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("li")
             |> Enum.count() == 2

      refute has_element?(lv, "#app-grants-empty")
    end

    test "signs an app out after confirming", %{conn: conn, scope: scope} do
      %{access_token: access} = grant_fixture(scope)
      [grant] = AppAuth.list_grants(scope)
      {:ok, lv, _html} = live(conn, ~p"/settings/apps")

      lv |> element("#revoke-app-grant-#{grant.id}") |> render_click()

      assert lv |> element("#revoke-app-grant-modal p") |> render() =~
               ~r/Revix for iOS on\s*<span class="font-medium">Revix for iOS<\/span>/

      lv |> element("#revoke-app-grant-modal button", "Sign out") |> render_click()

      refute has_element?(lv, "#revoke-app-grant-modal p")

      assert AppAuth.verify_access_token(access, "read") == {:error, :invalid}
      refute has_element?(lv, "#app-grant-#{grant.id}")
      assert has_element?(lv, "#app-grants-empty")
    end

    test "cancelling keeps the app signed in", %{conn: conn, scope: scope} do
      %{access_token: access} = grant_fixture(scope)
      [grant] = AppAuth.list_grants(scope)
      {:ok, lv, _html} = live(conn, ~p"/settings/apps")

      lv |> element("#revoke-app-grant-#{grant.id}") |> render_click()
      lv |> element("#revoke-app-grant-modal button", "Cancel") |> render_click()

      refute has_element?(lv, "#revoke-app-grant-modal p")

      assert {:ok, _, _} = AppAuth.verify_access_token(access, "read")
      assert has_element?(lv, "#app-grant-#{grant.id}")
    end

    test "copes with an app already signed out elsewhere", %{conn: conn, scope: scope} do
      grant_fixture(scope)
      [grant] = AppAuth.list_grants(scope)
      {:ok, lv, _html} = live(conn, ~p"/settings/apps")
      lv |> element("#revoke-app-grant-#{grant.id}") |> render_click()
      {:ok, _} = AppAuth.revoke_grant(scope, grant.id)

      lv |> element("#revoke-app-grant-modal button", "Sign out") |> render_click()

      refute has_element?(lv, "#app-grant-#{grant.id}")
    end

    test "ignores a sign-out of an app it doesn't list", %{conn: conn, scope: scope} do
      %{access_token: access} = grant_fixture(scope)
      {:ok, lv, _html} = live(conn, ~p"/settings/apps")

      render_hook(lv, "request_revoke", %{"id" => "nope"})
      render_hook(lv, "confirm_revoke", %{})

      assert {:ok, _, _} = AppAuth.verify_access_token(access, "read")
    end

    test "names an app dropped from the config by its id", %{conn: conn, scope: scope} do
      grant_fixture(scope)
      [grant] = AppAuth.list_grants(scope)
      Revix.Repo.update_all(Revix.AppAuth.Grant, set: [client_id: "revix-old"])

      {:ok, lv, _html} = live(conn, ~p"/settings/apps")

      assert has_element?(lv, "#app-grant-#{grant.id}", "revix-old · read, write")
    end

    test "names the scopes in French", %{conn: conn, scope: scope} do
      grant_fixture(scope)
      [grant] = AppAuth.list_grants(scope)

      {:ok, lv, _html} = live(conn, "/fr/settings/apps")

      assert has_element?(lv, "#app-grant-#{grant.id}", "Revix for iOS · lecture, écriture ·")
    end

    test "shows a scope it doesn't know as it is", %{conn: conn, scope: scope} do
      grant_fixture(scope)
      [grant] = AppAuth.list_grants(scope)
      Revix.Repo.update_all(Revix.AppAuth.Grant, set: [scopes: ["read", "admin"]])

      {:ok, lv, _html} = live(conn, ~p"/settings/apps")

      assert has_element?(lv, "#app-grant-#{grant.id}", "Revix for iOS · read, admin ·")
    end

    test "is in the settings menu", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/settings/apps")
      assert html =~ ~s(href="/settings/apps")
    end
  end
end
