defmodule RevixWeb.TagEditLiveTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.TagsFixtures

  alias Revix.Repo
  alias Revix.Tags.Tag

  setup :register_and_log_in_person

  test "signed-out visitors are sent to sign in" do
    tag = tag_fixture()

    assert {:error, {:redirect, %{to: "/people/signin"}}} =
             live(build_conn(), ~p"/tags/#{tag.id}/edit")
  end

  test "an unknown tag sends you home", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/", flash: %{"error" => "Tag not found."}}}} =
             live(conn, ~p"/tags/#{Revix.Ecto.Base58Id.autogenerate()}/edit")
  end

  test "someone else's tag is refused", %{conn: conn} do
    tag = tag_fixture(%{name: "Theirs"})
    path = "/tags/#{tag.id}/theirs"

    assert {:error, {:redirect, %{to: ^path, flash: %{"error" => error}}}} =
             live(conn, ~p"/tags/#{tag.id}/edit")

    assert error =~ "not allowed"
  end

  describe "the author" do
    setup %{person: person} do
      %{tag: tag_fixture(%{author_uri: person.uri, name: "Hiking"})}
    end

    test "changes the name and content, keeping the slug", %{conn: conn, tag: tag} do
      {:ok, view, _html} = live(conn, ~p"/tags/#{tag.id}/edit")

      assert {:error, {:redirect, %{to: "/tags/" <> _ = to}}} =
               view
               |> form("#tag-form", tag: %{name: "Hill walking", content: "*Up* we go"})
               |> render_submit()

      updated = Repo.get!(Tag, tag.id)
      assert updated.name == "Hill walking"
      assert updated.slug == "hiking"
      assert updated.content_html =~ "<em>Up</em>"
      assert to == "/tags/#{tag.id}/hiking"
    end

    test "sees errors in the name", %{conn: conn, tag: tag} do
      {:ok, view, _html} = live(conn, ~p"/tags/#{tag.id}/edit")

      html = view |> form("#tag-form", tag: %{name: ""}) |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert Repo.get!(Tag, tag.id).name == "Hiking"
    end

    test "changes the slug on its own", %{conn: conn, tag: tag} do
      {:ok, view, _html} = live(conn, ~p"/tags/#{tag.id}/edit")

      assert {:error, {:redirect, %{to: to}}} =
               view |> form("#slug-form", tag: %{slug: "hill-walking"}) |> render_submit()

      updated = Repo.get!(Tag, tag.id)
      assert updated.slug == "hill-walking"
      assert updated.name == "Hiking"
      assert to == "/tags/#{tag.id}/hill-walking"
    end

    test "sees errors in the slug", %{conn: conn, tag: tag, person: person} do
      tag_fixture(%{author_uri: person.uri, name: "Taken"})
      {:ok, view, _html} = live(conn, ~p"/tags/#{tag.id}/edit")

      html = view |> form("#slug-form", tag: %{slug: "taken"}) |> render_submit()

      assert html =~ "has already been taken"
      assert Repo.get!(Tag, tag.id).slug == "hiking"
    end

    test "deletes the tag after confirming, keeping its entries", %{
      conn: conn,
      tag: tag,
      person: person
    } do
      checkin = checkin_fixture(%{author_uri: person.uri})
      entry_tag_fixture(checkin, tag)
      {:ok, view, _html} = live(conn, ~p"/tags/#{tag.id}/edit")

      render_click(view, "request_delete", %{})
      assert has_element?(view, "#confirm-delete-tag")

      assert {:error, {:redirect, %{to: to}}} = render_click(view, "confirm_delete", %{})

      assert to == RevixWeb.CanonicalRoutes.person_path(person)
      refute Repo.get(Tag, tag.id)
      assert Repo.get(Revix.Entries.Entry, checkin.id)
    end

    test "says so when the tag was already deleted elsewhere", %{conn: conn, tag: tag} do
      {:ok, view, _html} = live(conn, ~p"/tags/#{tag.id}/edit")
      render_click(view, "request_delete", %{})
      Repo.delete!(tag)

      assert {:error, {:redirect, %{to: "/"}}} =
               result = render_click(view, "confirm_delete", %{})

      assert {:ok, conn} = follow_redirect(result, conn)
      assert html_response(conn, 200) =~ "Tag not found."
    end

    test "can back out of deleting", %{conn: conn, tag: tag} do
      {:ok, view, _html} = live(conn, ~p"/tags/#{tag.id}/edit")

      render_click(view, "request_delete", %{})
      render_click(view, "cancel_delete", %{})

      refute has_element?(view, "#confirm-delete-tag")
      assert Repo.get(Tag, tag.id)
    end
  end
end
