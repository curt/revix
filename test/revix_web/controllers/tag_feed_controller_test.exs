defmodule RevixWeb.TagFeedControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures

  setup do
    tag = tag_fixture(%{name: "Hiking"})
    place = place_fixture(%{name: "Trailhead Cafe"})
    tagged = checkin_fixture(%{author_uri: tag.author_uri, place_uri: place.uri})
    entry_tag_fixture(tagged, tag)
    draft = draft_post_fixture(%{author_uri: tag.author_uri, name: "Secret draft"})
    entry_tag_fixture(draft, tag)
    _untagged = post_fixture(%{author_uri: tag.author_uri, name: "Untagged post"})
    %{tag: tag}
  end

  test "the Atom feed lists the tag's published entries", %{conn: conn, tag: tag} do
    conn = get(conn, "/tags/#{tag.id}/feed.atom")
    body = response(conn, 200)

    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "atom"
    assert body =~ "<title>Hiking — Revix</title>"
    assert body =~ "Trailhead Cafe"
    refute body =~ "Secret draft"
    refute body =~ "Untagged post"
    assert body =~ RevixWeb.CanonicalRoutes.tag_feed_atom_url(tag.id)
  end

  test "the RSS feed lists the tag's published entries", %{conn: conn, tag: tag} do
    body = conn |> get("/tags/#{tag.id}/feed.rss") |> response(200)
    assert body =~ "<rss"
    assert body =~ "Trailhead Cafe"
    assert body =~ RevixWeb.CanonicalRoutes.tag_url(tag)
  end

  test "is not found for an unknown tag", %{conn: conn} do
    assert conn |> get("/tags/#{Revix.Ecto.Base58Id.autogenerate()}/feed.atom") |> response(404)
  end
end
