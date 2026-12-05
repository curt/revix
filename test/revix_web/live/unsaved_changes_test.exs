defmodule RevixWeb.UnsavedChangesTest do
  # Entry, place and trace forms carry the UnsavedChanges hook, which warns
  # before leaving with unsaved changes. Edit pages hand it the server's own
  # pending-edits flag through data-dirty.
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.{EntriesFixtures, PeopleFixtures, PlacesFixtures, TracesFixtures}

  alias Revix.People

  setup %{conn: conn} do
    {:ok, owner} = People.set_person_role(person_fixture(), :owner)
    place = place_fixture()

    %{
      conn: log_in_person(conn, owner),
      place: place,
      checkin: checkin_fixture(%{author_uri: owner.uri, place_uri: place.uri}),
      post: post_fixture(%{author_uri: owner.uri}),
      trace: trace_fixture(%{author_uri: owner.uri})
    }
  end

  test "entry, place and trace forms warn about unsaved changes", %{
    conn: conn,
    place: place,
    checkin: checkin,
    post: post,
    trace: trace
  } do
    for {path, selector} <- [
          {~p"/checkins/new", "#checkin-form"},
          {~p"/checkins/#{checkin.id}/edit", "#edit-checkin-form"},
          {~p"/places/#{place.id}/checkins/new", "#checkin-form-unsaved"},
          {~p"/posts/new", "#post-form"},
          {~p"/posts/#{post.id}/edit", "#edit-post-form"},
          {~p"/places/new", "#place-new-form"},
          {~p"/places/#{place.id}/edit", "#place-edit-form"},
          {~p"/traces/#{trace.id}/edit", "#trace-form"}
        ] do
      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, ~s(#{selector}[phx-hook="UnsavedChanges"])), path
    end
  end

  test "the from-place wrapper holds the check-in form", %{conn: conn, place: place} do
    {:ok, lv, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
    assert has_element?(lv, "#checkin-form-unsaved #checkin-form")
  end

  test "a checkin edit form reports pending edits", %{conn: conn, checkin: checkin} do
    {:ok, lv, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")
    assert has_element?(lv, ~s(#edit-checkin-form[data-dirty="false"]))

    render_change(lv, "validate", %{"checkin" => %{"content" => "Unsaved"}})
    assert has_element?(lv, ~s(#edit-checkin-form[data-dirty="true"]))
  end

  test "a post edit form reports pending edits", %{conn: conn, post: post} do
    {:ok, lv, _html} = live(conn, ~p"/posts/#{post.id}/edit")
    assert has_element?(lv, ~s(#edit-post-form[data-dirty="false"]))

    render_change(lv, "validate", %{"post" => %{"content" => "Unsaved"}})
    assert has_element?(lv, ~s(#edit-post-form[data-dirty="true"]))
  end
end
