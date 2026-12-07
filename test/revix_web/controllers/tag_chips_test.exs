defmodule RevixWeb.TagChipsTest do
  @moduledoc "Tag chips on entry and trace pages and in the public feed."
  use RevixWeb.ConnCase, async: true

  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures
  import Revix.TracesFixtures

  alias RevixWeb.CanonicalRoutes

  defp chips(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("a.p-category[href^='/tags/']")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  setup do
    tag = tag_fixture(%{name: "Hiking"})
    %{tag: tag, author_uri: tag.author_uri}
  end

  test "the checkin page shows its tags", %{conn: conn, tag: tag, author_uri: author_uri} do
    place = place_fixture()
    checkin = checkin_fixture(%{place_uri: place.uri, author_uri: author_uri})
    entry_tag_fixture(checkin, tag)

    html =
      conn
      |> get(CanonicalRoutes.checkin_path(%{id: checkin.id, place: place}))
      |> html_response(200)

    assert chips(html) == ["Hiking"]
  end

  test "the post page shows its tags", %{conn: conn, tag: tag, author_uri: author_uri} do
    post = post_fixture(%{author_uri: author_uri})
    entry_tag_fixture(post, tag)

    html = conn |> get(CanonicalRoutes.post_path(post)) |> html_response(200)
    assert chips(html) == ["Hiking"]
  end

  test "the trace page shows its tags", %{conn: conn, tag: tag, author_uri: author_uri} do
    trace = trace_fixture(%{author_uri: author_uri})
    trace_tag_fixture(trace, tag)

    html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)
    assert chips(html) == ["Hiking"]
  end

  test "the tag feed shows other tags on its entries", %{conn: conn, tag: tag} do
    other = tag_fixture(%{name: "Outdoors", author_uri: tag.author_uri})
    place = place_fixture()
    checkin = checkin_fixture(%{place_uri: place.uri, author_uri: tag.author_uri})
    post = post_fixture(%{author_uri: tag.author_uri})

    for entry <- [checkin, post], entry_tag <- [tag, other] do
      entry_tag_fixture(entry, entry_tag)
    end

    html = conn |> get(CanonicalRoutes.tag_path(tag)) |> html_response(200)
    assert chips(html) == ["Outdoors", "Outdoors"]
  end

  test "the public feed shows each entry's tags", %{conn: conn, tag: tag, author_uri: author_uri} do
    place = place_fixture()
    checkin = checkin_fixture(%{place_uri: place.uri, author_uri: author_uri})
    post = post_fixture(%{author_uri: author_uri})
    entry_tag_fixture(checkin, tag)
    entry_tag_fixture(post, tag)

    html = conn |> get(~p"/") |> html_response(200)
    assert chips(html) == ["Hiking", "Hiking"]
  end
end
