defmodule RevixWeb.PublicFilesPipelineTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PeopleFixtures
  import Revix.TagsFixtures

  test "feeds, discovery and sitemaps send secure headers" do
    person = person_fixture()
    tag = tag_fixture()

    for path <- [
          "/feed.atom",
          "/people/#{person.id}/feed.rss",
          "/tags/#{tag.id}/feed.atom",
          "/.well-known/nodeinfo",
          "/robots.txt",
          "/sitemap.xml",
          "/identicon/#{person.id}"
        ] do
      conn = get(build_conn(), path)
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"], path
    end
  end
end
