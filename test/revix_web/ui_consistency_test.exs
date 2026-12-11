defmodule RevixWeb.UIConsistencyTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.{EntriesFixtures, PeopleFixtures, PlacesFixtures, TagsFixtures, TracesFixtures}

  alias Revix.People
  alias RevixWeb.CanonicalRoutes

  @indexes [
    {"/posts", "/posts/new", "New post", "No posts yet.", [:owner]},
    {"/checkins", "/checkins/new", "New check-in", "No check-ins yet.",
     [:user, :contributor, :owner]},
    {"/places", "/places/new", "New place", "No places yet.", [:owner]},
    {"/traces", "/traces/new", "Upload trace", "No traces yet.", [:contributor, :owner]}
  ]

  test "all four empty indexes explain the empty collection to signed-out visitors", %{conn: conn} do
    for {path, action, _label, message, _roles} <- @indexes do
      doc = page(conn, path)

      assert LazyHTML.query(doc, "main .collection-empty") |> LazyHTML.text() |> String.trim() ==
               message

      assert LazyHTML.query(doc, "main a[href='#{action}']") |> Enum.empty?()
    end
  end

  test "index creation actions use the same style and label as their menu links",
       %{conn: conn} do
    for role <- [:user, :contributor, :owner] do
      {:ok, person} = People.set_person_role(person_fixture(), role)
      signed_in = log_in_person(conn, person)

      for {path, href, label, _message, roles} <- @indexes do
        doc = page(signed_in, path)
        action = LazyHTML.query(doc, "main header a.btn.btn-primary.btn-sm[href='#{href}']")
        menu = LazyHTML.query(doc, "nav a[href='#{href}']")

        if role in roles do
          assert String.trim(LazyHTML.text(action)) == label,
                 "#{role} missing #{href} action on #{path}"

          assert LazyHTML.attribute(menu, "aria-label") == [label]
        else
          assert Enum.empty?(action)
          assert Enum.empty?(menu)
        end
      end
    end
  end

  test "populated indexes omit their empty state", %{conn: conn} do
    place = place_fixture()
    checkin_fixture(%{place_uri: place.uri})
    post_fixture()
    trace_fixture()

    for {path, _, _, _, _} <- @indexes do
      assert Enum.empty?(LazyHTML.query(page(conn, path), "main .collection-empty"))
    end
  end

  test "detail pages use a common title and action row", %{conn: conn} do
    {:ok, person} = People.set_person_role(person_fixture(), :owner)
    conn = log_in_person(conn, person)
    place = place_fixture()
    checkin = checkin_fixture(%{author_uri: person.uri, place_uri: place.uri})
    post = post_fixture(%{author_uri: person.uri})
    trace = trace_fixture(%{author_uri: person.uri})
    tag = tag_fixture(%{author_uri: person.uri})

    for {path, action} <- [
          {CanonicalRoutes.place_path(place), "Check in"},
          {CanonicalRoutes.checkin_path(checkin.id, place.slug), "Edit"},
          {CanonicalRoutes.post_path(post), "Edit"},
          {CanonicalRoutes.person_path(person), "RSS"},
          {~p"/traces/#{trace.id}", "GPX"},
          {CanonicalRoutes.tag_path(tag), "RSS"}
        ] do
      doc = page(conn, path)
      assert [_] = doc |> LazyHTML.query("main .detail-header h1.text-3xl") |> Enum.to_list()
      assert doc |> LazyHTML.query(".detail-header .detail-actions") |> LazyHTML.text() =~ action
    end
  end

  test "all draft editors offer the same primary publish control", %{conn: conn} do
    {:ok, person} = People.set_person_role(person_fixture(), :owner)
    conn = log_in_person(conn, person)
    place = place_fixture()
    post = draft_post_fixture(%{author_uri: person.uri})

    checkin =
      checkin_fixture(%{
        author_uri: person.uri,
        place_uri: place.uri,
        published_at_utc: nil,
        published_at_local: nil,
        published_tz: nil
      })

    post_params = %{"post" => %{"name" => "Review post", "published_tz" => "Etc/UTC"}}

    checkin_params = %{
      "checkin" => %{
        "starts_at_local" =>
          NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second) |> NaiveDateTime.to_iso8601(),
        "starts_tz" => "Etc/UTC"
      }
    }

    manual = %{"name" => place.name, "latitude" => "40.0", "longitude" => "-105.0"}

    for {path, params} <- [
          {~p"/posts/new", post_params},
          {~p"/posts/#{post.id}/edit", post_params},
          {~p"/checkins/new", Map.put(checkin_params, "place_manual", manual)},
          {~p"/checkins/#{checkin.id}/edit", checkin_params},
          {~p"/places/#{place.id}/checkins/new", checkin_params}
        ] do
      {:ok, view, _html} = live(conn, path)

      assert has_element?(
               view,
               "button.btn-primary[name=action][value=publish][data-publish-trigger]"
             )

      assert has_element?(view, "button.btn-secondary[name=action][value=draft]")
      assert has_element?(view, "button.btn-ghost[name=action][value=view]")

      render_submit(view, "submit", Map.put(params, "action", "publish"))

      assert has_element?(
               view,
               "dialog[data-confirm-dialog-form] button.btn-primary[phx-click=confirm_publish]"
             )
    end
  end

  defp page(conn, path), do: conn |> get(path) |> html_response(200) |> LazyHTML.from_document()
end
