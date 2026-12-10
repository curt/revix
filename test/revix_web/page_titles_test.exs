defmodule RevixWeb.PageTitlesTest do
  # Every page names itself in the browser tab, so open tabs, history and
  # screen-reader announcements can tell pages apart.
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.{EntriesFixtures, PeopleFixtures, PlacesFixtures}

  alias Revix.People

  setup %{conn: conn} do
    {:ok, owner} = People.set_person_role(person_fixture(), :owner)
    place = place_fixture(%{name: "Corner Cafe"})

    %{
      conn: log_in_person(conn, owner),
      place: place,
      checkin: checkin_fixture(%{author_uri: owner.uri, place_uri: place.uri}),
      post: post_fixture(%{author_uri: owner.uri, name: "Trip notes"})
    }
  end

  test "signed-in LiveView pages have their own titles", %{
    conn: conn,
    place: place,
    checkin: checkin,
    post: post
  } do
    for {path, title} <- [
          {~p"/checkins/new", "New check-in"},
          {~p"/checkins/#{checkin.id}/edit", "Edit check-in at Corner Cafe"},
          {~p"/places/#{place.id}/checkins/new", "Check in at Corner Cafe"},
          {~p"/posts/new", "New post"},
          {~p"/posts/#{post.id}/edit", "Edit Trip notes"},
          {~p"/following", "Following"},
          {~p"/settings/notifications", "Email notifications"},
          {~p"/settings/site", "Site settings"},
          {~p"/pings", "Pings"},
          {~p"/places/new", "New place"},
          {~p"/places/#{place.id}/edit", "Edit Corner Cafe"},
          {~p"/places/#{place.id}/merge", "Merge Corner Cafe"}
        ] do
      {:ok, lv, _html} = live(conn, path)
      assert page_title(lv) == title, path
    end
  end

  test "an untitled post's edit page still says what it is", %{conn: conn, post: post} do
    for name <- [nil, ""] do
      {:ok, post} = post |> Ecto.Changeset.change(name: name) |> Revix.Repo.update()
      {:ok, lv, _html} = live(conn, ~p"/posts/#{post.id}/edit")
      assert page_title(lv) == "Edit post", inspect(name)
    end
  end

  test "account pages have their own titles", %{conn: conn} do
    for {conn, path, title} <- [
          {conn, ~p"/people/signin", "Sign in"},
          {conn, ~p"/people/settings", "Account settings"},
          {build_conn(), ~p"/people/register", "Register"}
        ] do
      conn = get(conn, path)
      assert title_of(conn) == "#{title} · #{conn.assigns.site.title}", path
    end
  end

  defp title_of(conn) do
    conn
    |> html_response(200)
    |> LazyHTML.from_document()
    |> LazyHTML.query("title")
    |> LazyHTML.text()
    |> String.trim()
  end
end
