defmodule RevixWeb.MicroformatsTest do
  @moduledoc """
  The microformats2 markup on public pages, as a parser would read it: each
  test queries the classes an mf2 parser looks for.
  """
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.TracesFixtures

  alias Revix.Repo

  defp named(person, attrs), do: person |> Ecto.Changeset.change(attrs) |> Repo.update!()

  defp page(conn, path), do: conn |> get(path) |> html_response(200) |> LazyHTML.from_document()

  defp q(html, selector), do: LazyHTML.query(html, selector)
  defp text(html, selector), do: html |> q(selector) |> LazyHTML.text() |> squish()
  defp attr(html, selector, name), do: html |> q(selector) |> LazyHTML.attribute(name)
  defp count(html, selector), do: html |> q(selector) |> Enum.count()
  defp squish(text), do: text |> String.split() |> Enum.join(" ")

  defp place_with_checkin(place_attrs, checkin_attrs \\ %{}) do
    place = place_fixture(Map.merge(%{name: "Pearl Cafe", slug: "pearl-cafe"}, place_attrs))
    checkin = checkin_fixture(Map.merge(%{place_uri: place.uri}, checkin_attrs))
    {place, checkin}
  end

  describe "checkin page" do
    test "is an h-entry with its own url and publish time", %{conn: conn} do
      {_place, checkin} = place_with_checkin(%{})
      html = page(conn, ~p"/checkins/#{checkin.id}/pearl-cafe")

      assert attr(html, ".h-entry > .u-url", "value") == [checkin.url]

      assert attr(html, ".h-entry > .dt-published", "value") ==
               [DateTime.to_iso8601(checkin.published_at_utc)]
    end

    test "names the author in the author h-card, without the verb", %{conn: conn} do
      author = person_fixture() |> named(%{display_name: "Ada Walker", username: "ada"})
      {_place, checkin} = place_with_checkin(%{}, %{author_uri: author.uri})
      html = page(conn, ~p"/checkins/#{checkin.id}/pearl-cafe")

      assert text(html, ".h-entry .p-author.h-card .p-name") == "Ada Walker"
      assert attr(html, ".h-entry .p-author.h-card .u-url", "href") == [author.url]
      refute text(html, ".h-entry .p-author.h-card") =~ "checked in"
    end

    test "names the author by username without a display name", %{conn: conn} do
      author = person_fixture() |> named(%{display_name: nil, username: "ada"})
      {_place, checkin} = place_with_checkin(%{}, %{author_uri: author.uri})
      html = page(conn, ~p"/checkins/#{checkin.id}/pearl-cafe")

      assert text(html, ".h-entry .p-author.h-card .p-name") == "ada"
    end

    test "has the place as a location h-card with coordinates and address", %{conn: conn} do
      {place, checkin} =
        place_with_checkin(%{
          coordinates: %Geo.Point{coordinates: {-105.25, 40.0}, srid: 4326},
          locality: "Boulder",
          postal_code: "80302"
        })

      html = page(conn, ~p"/checkins/#{checkin.id}/pearl-cafe")
      location = q(html, ".h-entry .p-location.h-card")

      assert text(location, ".p-name") == "Pearl Cafe"
      assert attr(location, ".u-url", "href") == [place.url]
      assert attr(location, ".p-latitude", "value") == ["40.0"]
      assert attr(location, ".p-longitude", "value") == ["-105.25"]
      assert attr(location, ".p-locality", "value") == ["Boulder"]
      assert attr(location, ".p-postal-code", "value") == ["80302"]
      assert count(location, ".p-street-address") == 0
    end

    test "tags companions as person h-cards", %{conn: conn} do
      author = person_fixture()
      friend = person_fixture() |> named(%{display_name: "Grace"})
      {_place, checkin} = place_with_checkin(%{}, %{author_uri: author.uri})

      {:ok, _} =
        Revix.EntryPeople.add_companion(person_scope_fixture(author), checkin.uri, friend.uri)

      html = page(conn, ~p"/checkins/#{checkin.id}/pearl-cafe")

      assert attr(html, ".h-entry .p-category.h-card .p-name", "value") == ["Grace"]
      assert attr(html, ".h-entry .p-category.h-card .u-url", "value") == [friend.url]
    end

    test "marks its photos", %{conn: conn} do
      author = person_fixture()
      {_place, checkin} = place_with_checkin(%{}, %{author_uri: author.uri})
      image = Revix.MediaFixtures.image_fixture(%{author_uri: author.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: checkin.id, image_id: image.id})

      html = page(conn, ~p"/checkins/#{checkin.id}/pearl-cafe")

      assert count(html, ".h-entry figure img.u-photo") == 1
    end
  end

  describe "tags" do
    test "a checkin names its tags as plain categories", %{conn: conn} do
      {_place, checkin} = place_with_checkin(%{})
      tag = Revix.TagsFixtures.tag_fixture(%{name: "Coffee"})
      Revix.TagsFixtures.entry_tag_fixture(checkin, tag)

      html = page(conn, ~p"/checkins/#{checkin.id}/pearl-cafe")

      assert text(html, ".h-entry a.p-category") == "Coffee"
      assert count(html, ".h-entry .p-category.h-card") == 0
    end

    test "the tag page is a named h-feed of h-entries", %{conn: conn} do
      {_place, checkin} = place_with_checkin(%{})
      tag = Revix.TagsFixtures.tag_fixture(%{name: "Coffee", author_uri: checkin.author_uri})
      Revix.TagsFixtures.entry_tag_fixture(checkin, tag)

      html = page(conn, "/tags/#{tag.id}/coffee")

      assert attr(html, ".h-feed > .p-name", "value") == ["Coffee"]
      assert count(html, ".h-feed .h-entry") == 1
      assert attr(html, ".h-feed .h-entry data.p-category", "value") == ["Coffee"]
      assert count(html, ".h-feed .h-entry a.p-category") == 0
    end
  end

  describe "post page" do
    test "is an h-entry with url, author, summary, and locations", %{conn: conn} do
      author = person_fixture() |> named(%{display_name: "Ada Walker"})
      place = place_fixture(%{name: "Pearl Cafe", slug: "pearl-cafe"})

      post =
        post_fixture(%{author_uri: author.uri, name: "A walk", summary: "Short and sweet."})

      Repo.insert!(%Revix.EntryPlaces.EntryPlace{entry_uri: post.uri, place_uri: place.uri})

      html = page(conn, RevixWeb.CanonicalRoutes.post_path(post))

      assert attr(html, ".h-entry > .u-url", "value") == [post.url]
      assert text(html, ".h-entry .p-author.h-card .p-name") == "Ada Walker"
      assert attr(html, ".h-entry > .p-summary", "value") == ["Short and sweet."]
      assert text(html, ".h-entry .p-location.h-card .p-name") == "Pearl Cafe"
    end

    test "has no summary property without a summary", %{conn: conn} do
      post = post_fixture(%{name: "A walk", summary: nil})
      html = page(conn, RevixWeb.CanonicalRoutes.post_path(post))

      assert count(html, ".p-summary") == 0
    end
  end

  describe "place page" do
    test "gives the h-card its content as a note", %{conn: conn} do
      place = place_fixture(%{slug: "pearl-cafe", content_html: "<p>Good coffee.</p>"})
      html = page(conn, ~p"/places/#{place.id}/pearl-cafe")

      assert text(html, ".h-card .p-note") == "Good coffee."
      assert count(html, ".h-card .e-content") == 0
    end
  end

  describe "trace page" do
    test "is an h-entry with name, url, start, and end", %{conn: conn} do
      trace = trace_fixture(%{name: "Flagstaff loop"})
      {:ok, trace} = Revix.Traces.get_trace(trace.id)
      html = page(conn, ~p"/traces/#{trace.id}")

      assert text(html, ".h-entry .p-name") == "Flagstaff loop"

      assert attr(html, ".h-entry > .u-url", "value") == [
               RevixWeb.CanonicalRoutes.trace_url(trace)
             ]

      assert attr(html, ".h-entry > .dt-start", "value") == [
               DateTime.to_iso8601(trace.starts_at_utc)
             ]

      assert attr(html, ".h-entry .dt-end", "datetime") == [
               DateTime.to_iso8601(trace.ends_at_utc)
             ]
    end
  end

  describe "person page" do
    test "is an h-card with name, nickname, urls, photo, and note", %{conn: conn} do
      person =
        person_fixture()
        |> named(%{
          display_name: "Ada Walker",
          username: "ada",
          summary_html: "<p>Walks a lot.</p>"
        })

      html = page(conn, ~p"/@ada")
      card = q(html, ".h-card")

      assert text(card, "h1.p-name") == "Ada Walker"
      assert attr(card, ".p-nickname", "value") == ["ada"]
      assert attr(card, ".u-url", "value") == [person.url]
      assert attr(card, ".u-uid", "value") == [person.uri]
      assert attr(card, ".u-photo", "value") == [RevixWeb.CanonicalRoutes.avatar_url(person)]
      assert text(card, ".p-note") == "Walks a lot."
    end

    test "falls back to the username for the name", %{conn: conn} do
      person_fixture() |> named(%{display_name: nil, username: "ada"})
      html = page(conn, ~p"/@ada")

      assert text(html, ".h-card h1.p-name") == "ada"
    end

    test "has a feed of the person's entries", %{conn: conn} do
      person = person_fixture() |> named(%{display_name: "Ada Walker", username: "ada"})
      {_place, checkin} = place_with_checkin(%{}, %{author_uri: person.uri})
      html = page(conn, ~p"/@ada")

      assert attr(html, ".h-feed .h-entry .u-url", "href") == [checkin.url]
    end
  end

  describe "home feed" do
    test "is a named h-feed of h-entries", %{conn: conn} do
      author = person_fixture() |> named(%{display_name: "Ada Walker"})
      {place, checkin} = place_with_checkin(%{}, %{author_uri: author.uri})
      html = page(conn, ~p"/")
      entry = q(html, ".h-feed .h-entry")

      assert [_title] = attr(html, ".h-feed > .p-name", "value")
      assert attr(entry, ".u-url", "href") == [checkin.url]
      assert text(entry, ".p-name") == place.name

      assert attr(entry, ".dt-published", "value") == [
               DateTime.to_iso8601(checkin.published_at_utc)
             ]

      assert attr(entry, ".dt-start", "datetime") == [
               DateTime.to_iso8601(checkin.starts_at_utc)
             ]

      assert attr(entry, ".p-author.h-card .p-name", "value") == ["Ada Walker"]
      assert attr(entry, ".p-author.h-card .u-url", "value") == [author.url]
      assert count(entry, ".p-author.h-card img.u-photo") == 1
    end

    test "gives an entry its snippet as a summary and its companions as person tags", %{
      conn: conn
    } do
      author = person_fixture()
      friend = person_fixture() |> named(%{display_name: "Grace"})

      {_place, checkin} =
        place_with_checkin(%{}, %{author_uri: author.uri, content: "Good coffee."})

      {:ok, _} =
        Revix.EntryPeople.add_companion(person_scope_fixture(author), checkin.uri, friend.uri)

      entry = conn |> page(~p"/") |> q(".h-feed .h-entry")

      assert text(entry, ".p-summary") == "Good coffee."
      assert attr(entry, ".p-category.h-card .p-name", "value") == ["Grace"]
    end

    test "marks a like as a like of its entry", %{conn: conn} do
      {_place, checkin} = place_with_checkin(%{})
      Revix.LikesFixtures.like_fixture(%{object_uri: checkin.uri})
      html = page(conn, ~p"/")

      assert attr(html, ".h-feed .h-entry .u-like-of", "href") == [checkin.url]
    end

    test "marks a comment as a reply to its entry", %{conn: conn} do
      conn = log_in_person(conn, person_fixture())
      {_place, checkin} = place_with_checkin(%{})
      comment = comment_fixture(person_scope_fixture(), checkin)

      {:ok, view, _html} = live(conn, ~p"/")
      html = view |> render() |> LazyHTML.from_fragment()
      reply = html |> q(".h-entry") |> Enum.find(&(count(&1, ".u-in-reply-to") > 0))

      assert attr(reply, ".u-in-reply-to", "value") == [checkin.url]
      assert comment.url in attr(reply, "data.u-url", "value")
    end
  end

  describe "signed in" do
    setup %{conn: conn} do
      %{conn: log_in_person(conn, person_fixture())}
    end

    test "the person page is the same h-card", %{conn: conn} do
      person =
        person_fixture()
        |> named(%{display_name: nil, username: "ada", summary_html: "<p>Walks a lot.</p>"})

      {:ok, view, _html} = live(conn, ~p"/@ada")
      card = view |> render() |> LazyHTML.from_fragment() |> q(".h-card")

      assert text(card, "h1.p-name") == "ada"
      assert attr(card, ".p-nickname", "value") == ["ada"]
      assert attr(card, ".u-url", "value") == [person.url]
      assert attr(card, ".u-uid", "value") == [person.uri]
      assert attr(card, ".u-photo", "value") == [RevixWeb.CanonicalRoutes.avatar_url(person)]
      assert text(card, ".p-note") == "Walks a lot."
      assert attr(card, ".h-feed > .p-name", "value") == ["ada"]
    end

    test "the home feed is named", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      html = view |> render() |> LazyHTML.from_fragment()

      assert [_title] = attr(html, ".h-feed > .p-name", "value")
    end
  end

  describe "index pages" do
    test "the checkins index is an h-feed of h-entries", %{conn: conn} do
      {place, checkin} = place_with_checkin(%{})
      html = page(conn, ~p"/checkins")
      entry = q(html, ".h-feed .h-entry")

      assert attr(entry, ".u-url", "href") == [~p"/checkins/#{checkin.id}/pearl-cafe"]
      assert text(entry, ".p-name") == place.name

      assert attr(entry, ".dt-published", "value") ==
               [DateTime.to_iso8601(checkin.published_at_utc)]
    end

    test "the posts index is an h-feed of h-entries", %{conn: conn} do
      post = post_fixture(%{name: "A walk"})
      html = page(conn, ~p"/posts")
      entry = q(html, ".h-feed .h-entry")

      assert attr(entry, ".u-url", "href") == [post.url]
      assert text(entry, ".p-name") == "A walk"
      assert attr(entry, ".dt-published", "value") == [DateTime.to_iso8601(post.published_at_utc)]
    end

    test "the places index lists h-cards", %{conn: conn} do
      {place, _checkin} = place_with_checkin(%{})
      html = page(conn, ~p"/places")

      assert attr(html, ".h-card .u-url.p-name", "href") == [place.url]
    end

    test "the traces index is an h-feed of h-entries", %{conn: conn} do
      trace = trace_fixture(%{name: "Flagstaff loop"})
      html = page(conn, ~p"/traces")
      entry = q(html, ".h-feed .h-entry")

      assert attr(entry, ".u-url", "href") == [~p"/traces/#{trace.id}"]
      assert text(entry, ".p-name") == "Flagstaff loop"
    end
  end
end
