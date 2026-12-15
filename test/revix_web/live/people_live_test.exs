defmodule RevixWeb.PeopleLiveTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures

  alias Revix.Federation.Actors
  alias Revix.People
  alias Revix.People.Person
  alias Revix.Repo

  defp owner! do
    {:ok, owner} = People.set_person_role(person_fixture(), :owner)
    owner
  end

  defp named!(person, name) do
    {:ok, person} =
      person |> Person.display_name_changeset(%{display_name: name}) |> Repo.update()

    person
  end

  defp remote!(uri, name) do
    {:ok, person} =
      Actors.upsert_remote_person(%{
        uri: uri,
        public_key: "k",
        username: "u",
        display_name: name
      })

    person
  end

  test "redirects a non-owner home", %{conn: conn} do
    conn = log_in_person(conn, person_fixture())

    assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/settings/people")
    assert flash["error"] == "You do not have permission to access this page."
  end

  describe "as the owner" do
    setup %{conn: conn} do
      owner = owner!()
      %{conn: log_in_person(conn, owner), owner: owner}
    end

    test "lists local people with role and verification", %{conn: conn, owner: owner} do
      ada = person_fixture() |> named!("Ada")
      eve = unconfirmed_person_fixture() |> named!("Eve")
      remote!("https://remote.example/people/r", "Remote Rita")

      {:ok, lv, html} = live(conn, ~p"/settings/people")

      assert has_element?(lv, "#person-#{owner.id} [data-role]", "Owner")
      assert has_element?(lv, "#person-#{ada.id} [data-role]", "User")
      assert has_element?(lv, "#person-#{ada.id}", ada.email)
      assert has_element?(lv, "#person-#{eve.id} [data-unverified]")
      refute has_element?(lv, "#person-#{ada.id} [data-unverified]")
      refute has_element?(lv, "#person-#{ada.id}", "You")
      refute has_element?(lv, "#person-#{ada.id} a[href='#{ada.uri}']")
      assert has_element?(lv, "#person-#{owner.id} [data-role].badge-primary")
      assert has_element?(lv, "#person-#{ada.id} [data-role].badge-ghost")
      refute has_element?(lv, "#remote-search")
      refute html =~ "Remote Rita"
    end

    test "offers no role or confirm actions on the owner's own row", %{conn: conn, owner: owner} do
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      refute has_element?(lv, "#person-#{owner.id} button")
      assert has_element?(lv, "#person-#{owner.id}", "You")
    end

    test "offers the other two roles for a person", %{conn: conn} do
      ada = person_fixture()
      {:ok, cleo} = People.set_person_role(person_fixture(), :contributor)
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      assert has_element?(lv, "#role-#{ada.id}-contributor", "Make contributor")
      assert has_element?(lv, "#role-#{ada.id}-owner", "Make owner")
      refute has_element?(lv, "#role-#{ada.id}-user")
      assert has_element?(lv, "#role-#{cleo.id}-user", "Make user")
      assert has_element?(lv, "#person-#{cleo.id} [data-role].badge-secondary", "Contributor")
    end

    test "names a person without a display name by email", %{conn: conn} do
      ada = person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      assert has_element?(lv, "#person-#{ada.id} p.font-medium", ada.email)
      refute has_element?(lv, "#person-#{ada.id} p.font-medium span")
    end

    test "warns before making someone an owner", %{conn: conn} do
      ada = person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{ada.id}-contributor") |> render_click()
      refute has_element?(lv, "#role-modal", "Owners run the whole site")
      refute has_element?(lv, "#role-modal", "API tokens")
      lv |> element("#role-modal button", "Cancel") |> render_click()

      lv |> element("#role-#{ada.id}-owner") |> render_click()
      assert has_element?(lv, "#role-modal", "Owners run the whole site")
    end

    test "notes that demoting an owner revokes their tokens", %{conn: conn} do
      {:ok, other} = People.set_person_role(person_fixture(), :owner)
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{other.id}-user") |> render_click()
      assert has_element?(lv, "#role-modal", "Their API tokens will be revoked.")
    end

    test "ignores an unknown person", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      render_click(lv, "request_role", %{"id" => "nobody00000", "role" => "owner"})

      refute has_element?(lv, "#role-modal")
    end

    test "changes a role after confirming", %{conn: conn} do
      ada = person_fixture() |> named!("Ada")
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{ada.id}-owner") |> render_click()
      assert has_element?(lv, "#role-modal", "Ada")
      assert has_element?(lv, "#role-modal", "Owner")
      assert Repo.get!(Person, ada.id).role == :user

      html = lv |> element("#role-modal button", "Change role") |> render_click()

      assert Repo.get!(Person, ada.id).role == :owner
      assert html =~ "Ada is now Owner."
      assert has_element?(lv, "#flash-info", "Ada is now Owner.")
      refute has_element?(lv, "#role-modal")
      assert has_element?(lv, "#person-#{ada.id} [data-role]", "Owner")
    end

    test "closes the person's open LiveViews after changing their role", %{conn: conn} do
      ada = person_fixture()
      token = People.generate_person_session_token(ada)
      RevixWeb.Endpoint.subscribe("people_sessions:#{Base.url_encode64(token)}")
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{ada.id}-owner") |> render_click()
      refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
      lv |> element("#role-modal button", "Change role") |> render_click()

      assert_received %Phoenix.Socket.Broadcast{event: "disconnect"}
    end

    test "ignores a second click on Change role", %{conn: conn} do
      ada = person_fixture() |> named!("Ada")
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{ada.id}-owner") |> render_click()
      render_click(lv, "confirm_role", %{})
      html = render_click(lv, "confirm_role", %{})

      assert html =~ "Ada is now Owner."
      assert Repo.get!(Person, ada.id).role == :owner
    end

    test "ignores a second click on Confirm email", %{conn: conn} do
      eve = unconfirmed_person_fixture() |> named!("Eve")
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#confirm-#{eve.id}") |> render_click()
      render_click(lv, "confirm_email", %{})
      html = render_click(lv, "confirm_email", %{})

      assert html =~ "Confirmed Eve&#39;s email."
    end

    test "treats a non-string search as blank", %{conn: conn} do
      rita = remote!("https://remote.example/people/rita", "Rita Remote")
      {:ok, lv, _html} = live(conn, "/settings/people?tab=remote&q[]=x")

      assert has_element?(lv, "#person-#{rita.id}")
    end

    test "cancelling leaves the role alone", %{conn: conn} do
      ada = person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{ada.id}-contributor") |> render_click()
      lv |> element("#role-modal button", "Cancel") |> render_click()

      refute has_element?(lv, "#role-modal")
      assert Repo.get!(Person, ada.id).role == :user
    end

    test "ignores a role outside the permitted values", %{conn: conn} do
      ada = person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      render_click(lv, "request_role", %{"id" => ada.id, "role" => "admin"})

      refute has_element?(lv, "#role-modal")
    end

    test "reports a person deleted in another tab", %{conn: conn} do
      ada = person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{ada.id}-owner") |> render_click()
      Repo.delete!(ada)
      html = lv |> element("#role-modal button", "Change role") |> render_click()

      assert has_element?(lv, "#flash-error", "That person no longer exists.")
      assert html =~ "That person no longer exists."
      refute has_element?(lv, "#person-#{ada.id}")
    end

    test "refuses the owner's own role even if forced", %{conn: conn, owner: owner} do
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      render_click(lv, "request_role", %{"id" => owner.id, "role" => "user"})
      html = render_click(lv, "confirm_role", %{})

      assert html =~ "You can&#39;t change your own role."
      assert Repo.get!(Person, owner.id).role == :owner
    end

    test "refuses an owner demoted in the meantime", %{conn: conn, owner: owner} do
      ada = person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#role-#{ada.id}-owner") |> render_click()
      {:ok, _} = People.set_person_role(owner, :user)
      html = lv |> element("#role-modal button", "Change role") |> render_click()

      assert html =~ "You no longer have permission to change roles."
      assert Repo.get!(Person, ada.id).role == :user
    end

    test "confirms an unverified email after confirming", %{conn: conn} do
      eve = unconfirmed_person_fixture() |> named!("Eve")
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#confirm-#{eve.id}") |> render_click()
      assert has_element?(lv, "#confirm-modal", eve.email)
      html = lv |> element("#confirm-modal button", "Confirm email") |> render_click()

      assert Repo.get!(Person, eve.id).confirmed_at
      assert html =~ "Confirmed Eve&#39;s email."
      assert has_element?(lv, "#flash-info", "Confirmed Eve")
      refute has_element?(lv, "#confirm-modal")
      refute has_element?(lv, "#person-#{eve.id} [data-unverified]")
      refute has_element?(lv, "#confirm-#{eve.id}")
    end

    test "cancelling leaves the email unconfirmed", %{conn: conn} do
      eve = unconfirmed_person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#confirm-#{eve.id}") |> render_click()
      lv |> element("#confirm-modal button", "Cancel") |> render_click()

      refute has_element?(lv, "#confirm-modal")
      refute Repo.get!(Person, eve.id).confirmed_at
    end

    test "reports an email confirmed in another tab", %{conn: conn} do
      eve = unconfirmed_person_fixture()
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      lv |> element("#confirm-#{eve.id}") |> render_click()
      {:ok, _} = People.confirm_person_email(eve)
      html = lv |> element("#confirm-modal button", "Confirm email") |> render_click()

      assert html =~ "That email is already confirmed."
      refute has_element?(lv, "#confirm-#{eve.id}")
    end

    test "the remote tab searches remote people, read-only", %{conn: conn, owner: owner} do
      rita = remote!("https://remote.example/people/rita", "Rita Remote")
      remote!("https://remote.example/people/sam", "Sam Remote")

      {:ok, lv, _html} = live(conn, ~p"/settings/people?tab=remote")

      assert has_element?(lv, "#person-#{rita.id} p.font-medium", "Rita Remote")
      assert has_element?(lv, "#person-#{rita.id}", "@u")
      assert has_element?(lv, "#person-#{rita.id} a[href='#{rita.uri}']")
      refute has_element?(lv, "#person-#{rita.id} [data-role]")
      refute has_element?(lv, "#person-#{owner.id}")
      refute has_element?(lv, "#people button")

      lv |> form("#remote-search", %{"q" => "rita"}) |> render_change()

      assert_patch(lv, ~p"/settings/people?tab=remote&q=rita")
      assert has_element?(lv, "#person-#{rita.id}")
      refute has_element?(lv, "#people", "Sam Remote")
    end

    test "names a remote person without a display name by username", %{conn: conn} do
      {:ok, nameless} =
        Actors.upsert_remote_person(%{
          uri: "https://r.test/people/n",
          public_key: "k",
          username: "nameless"
        })

      {:ok, lv, _html} = live(conn, ~p"/settings/people?tab=remote")

      name = lv |> element("#person-#{nameless.id} p.font-medium") |> render()
      assert name =~ ~r/>\s*nameless\s*<span/
    end

    test "says when no remote person matches", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/people?tab=remote&q=nobody")
      assert has_element?(lv, "#people-empty")
      refute has_element?(lv, "#people")
    end

    test "tabs link between local and remote", %{conn: conn, owner: owner} do
      # Nothing in this person's name or URI contains a search term by chance.
      bo = remote!("https://r.test/people/b", "Bo")
      {:ok, lv, _html} = live(conn, ~p"/settings/people")

      assert has_element?(lv, "nav#people-tabs[aria-label='Local or remote people']")
      refute has_element?(lv, "[role='tablist']")
      assert has_element?(lv, "#people-tabs a[aria-current='page']", "Local")
      refute has_element?(lv, "#people-tabs a[aria-current='page']", "Remote")
      lv |> element("#people-tabs a", "Remote") |> render_click()
      assert_patch(lv, ~p"/settings/people?tab=remote")
      refute has_element?(lv, "#person-#{owner.id}")
      assert has_element?(lv, "#person-#{bo.id}")
      refute has_element?(lv, "#people-tabs a[aria-current='page']", "Local")
      assert has_element?(lv, "#people-tabs a[aria-current='page']", "Remote")
    end
  end
end
