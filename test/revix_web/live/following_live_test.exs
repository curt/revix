defmodule RevixWeb.FollowingLiveTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures
  import Revix.FederationFixtures

  alias Revix.Follows
  alias Revix.Follows.Follow
  alias Revix.Repo

  setup do
    stub_actor()
    :ok
  end

  describe "/following" do
    test "redirects unauthenticated user to sign-in", %{conn: conn} do
      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/following")
      assert path =~ "/people/signin"
    end

    test "renders for any authenticated user (not owner-only)", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, _lv, html} = live(conn, ~p"/following")

      assert html =~ "Following"
    end

    test "shows empty state when not following anyone", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, _lv, html} = live(conn, ~p"/following")

      assert html =~ "Not following anyone yet"
    end

    test "follow event creates a follow record", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, lv, _html} = live(conn, ~p"/following")

      target_uri = "https://remote.example.com/users/alice"

      html =
        lv
        |> form("form", %{"target_uri" => target_uri})
        |> render_submit()

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#follow-form button[disabled]")
             |> LazyHTML.text() =~ "Following…"

      assert render_async(lv) =~ "Follow request sent"
      assert Follows.following?(person.uri, target_uri)
      assert_follow_ready(lv)
      refute has_element?(lv, "#follow-target[value='#{target_uri}']")
    end

    test "follow event shows self-follow error", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, lv, _html} = live(conn, ~p"/following")

      lv |> form("form", %{"target_uri" => person.uri}) |> render_submit()

      assert render_async(lv) =~ "cannot follow yourself"
      assert_follow_ready(lv)
    end

    test "follow event shows error when actor cannot be resolved", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, lv, _html} = live(conn, ~p"/following")

      stub_actor_not_found()

      lv
      |> form("form", %{"target_uri" => "https://remote.example.com/users/missing"})
      |> render_submit()

      assert render_async(lv) =~ "Failed to send follow request"
      assert_follow_ready(lv)
      refute has_element?(lv, "#follow-target[aria-invalid=true]")
      assert has_element?(lv, "#follow-target[value='https://remote.example.com/users/missing']")
    end

    test "typing keeps the entered URI in the form", %{conn: conn} do
      {:ok, lv, _html} = live(log_in_person(conn, person_fixture()), ~p"/following")
      target_uri = "https://remote.example.com/users/dana"

      lv |> form("#follow-form", %{"target_uri" => target_uri}) |> render_change()

      assert has_element?(lv, "#follow-target[value='#{target_uri}']")
    end

    test "blank and malformed actor URIs stay inline without starting a request", %{conn: conn} do
      {:ok, lv, _html} = live(log_in_person(conn, person_fixture()), ~p"/following")

      for value <- ["", "not-an-actor", "https:///users/alice", "http://remote.example.com/alice"] do
        html = lv |> form("#follow-form", %{"target_uri" => value}) |> render_submit()

        assert has_element?(
                 lv,
                 "#follow-target[aria-invalid=true][aria-describedby=follow-target-error]"
               )

        assert has_element?(lv, "#follow-target-error", "https://example.com/users/alice")
        refute html =~ "Failed to send follow request"
        refute has_element?(lv, "#follow-form button[disabled]")
      end

      assert has_element?(lv, "#follow-target[value='http://remote.example.com/alice']")
    end

    test "unfollow event soft-deletes the follow", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      scope = person_scope_fixture(person)

      target_uri = "https://remote.example.com/users/alice"
      {:ok, _} = Follows.follow(scope, target_uri)

      {:ok, lv, _html} = live(conn, ~p"/following")

      html =
        lv
        |> element("button[phx-click='unfollow'][phx-value-following_uri='#{target_uri}']")
        |> render_click()

      assert html =~ "Unfollowed"
      refute Follows.following?(person.uri, target_uri)
    end

    test "accept event sets accepted_at and enqueues DeliverAcceptFollowWorker", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      Application.put_env(:revix, :follows, auto_accept: false)
      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)

      follower_uri = "https://remote.example.com/users/bob"
      id = Revix.Ecto.Base58Id.autogenerate()

      follow =
        Repo.insert!(%Follow{
          id: id,
          uri: "https://remote.example.com/follows/#{id}",
          follower_uri: follower_uri,
          following_uri: person.uri,
          origin: :remote
        })

      {:ok, lv, _html} = live(conn, ~p"/following")

      # Switch to followers tab to reveal the Accept button
      lv
      |> element("button[phx-click='switch_tab'][phx-value-tab='followers']")
      |> render_click()

      html =
        lv
        |> element("button[phx-click='accept'][phx-value-follow_id='#{follow.id}']")
        |> render_click()

      render(lv)

      assert html =~ "Follower accepted"
      assert Repo.get!(Follow, follow.id).accepted_at != nil

      assert_enqueued(
        worker: Revix.Workers.DeliverAcceptFollowWorker,
        args: %{"follow_id" => follow.id}
      )
    end

    test "tab switch shows followers tab", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, lv, _html} = live(conn, ~p"/following")

      html =
        lv
        |> element("button[phx-click='switch_tab'][phx-value-tab='followers']")
        |> render_click()

      assert html =~ "No followers yet"
    end

    test "invalid tab value does not crash and falls back safely", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, lv, _html} = live(conn, ~p"/following")
      html = render_hook(lv, "switch_tab", %{"tab" => "not-a-tab"})

      assert html =~ "Following"
    end

    test "unfollow shows not-found error when not following that URI", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, lv, _html} = live(conn, ~p"/following")

      html =
        render_hook(lv, "unfollow", %{
          "following_uri" => "https://remote.example.com/users/nobody"
        })

      assert html =~ "Follow not found"
    end

    test "accept shows not-found error when follow ID does not exist", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      {:ok, lv, _html} = live(conn, ~p"/following")

      nonexistent_id = Revix.Ecto.Base58Id.autogenerate()
      html = render_hook(lv, "accept", %{"follow_id" => nonexistent_id})

      assert html =~ "Follow not found"
    end

    test "followers tab renders URI fallback when follower has no person record", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)

      Application.put_env(:revix, :follows, auto_accept: false)
      on_exit(fn -> Application.put_env(:revix, :follows, auto_accept: true) end)

      follower_uri = "https://remote.example.com/users/unknown-person"
      id = Revix.Ecto.Base58Id.autogenerate()

      Repo.insert!(%Follow{
        id: id,
        uri: "https://remote.example.com/follows/#{id}",
        follower_uri: follower_uri,
        following_uri: person.uri,
        origin: :remote
      })

      {:ok, lv, _html} = live(conn, ~p"/following")

      html =
        lv
        |> element("button[phx-click='switch_tab'][phx-value-tab='followers']")
        |> render_click()

      assert html =~ follower_uri
    end

    test "following list avatar has an alt attribute for a resolvable local person",
         %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      scope = person_scope_fixture(person)

      target = person_fixture()
      {:ok, target} = Revix.People.update_person_display_name(target, %{display_name: "Jill"})

      {:ok, _} = Follows.follow(scope, target.uri)

      {:ok, _lv, html} = live(conn, ~p"/following")

      assert html =~ ~s(alt="Jill")
    end

    test "PubSub :follows_updated refreshes the follow lists", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      scope = person_scope_fixture(person)

      {:ok, lv, _html} = live(conn, ~p"/following")
      Ecto.Adapters.SQL.Sandbox.allow(Revix.Repo, self(), lv.pid)
      pid = lv.pid

      on_exit(fn ->
        ref = Process.monitor(pid)
        Process.exit(pid, :shutdown)

        receive do
          {:DOWN, ^ref, :process, ^pid, _} -> :ok
        after
          500 -> :ok
        end
      end)

      target_uri = "https://remote.example.com/users/carol"
      stub_actor(target_uri)
      {:ok, _} = Follows.follow(scope, target_uri)

      Phoenix.PubSub.broadcast(Revix.PubSub, "follows:#{person.uri}", :follows_updated)
      render(lv)

      assert render(lv) =~ target_uri
    end
  end

  # Once a follow attempt finishes, the form can be used again.
  defp assert_follow_ready(lv) do
    refute has_element?(lv, "#follow-form button[disabled]")
    refute has_element?(lv, "#follow-target[readonly]")
    assert has_element?(lv, "#follow-form button[type=submit]", "Follow")
  end
end
