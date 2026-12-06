defmodule RevixWeb.TagControllerTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures
  import Revix.TracesFixtures

  setup do
    author = person_fixture()
    tag = tag_fixture(%{author_uri: author.uri, name: "Hiking"})
    %{author: author, tag: tag, path: "/tags/#{tag.id}/hiking"}
  end

  defp doc(html), do: LazyHTML.from_document(html)

  defp texts(doc, selector),
    do: doc |> LazyHTML.query(selector) |> Enum.map(&String.trim(LazyHTML.text(&1)))

  describe "show" do
    test "redirects to the canonical slug path", %{conn: conn, tag: tag, path: path} do
      conn = get(conn, ~p"/tags/#{tag.id}")
      assert conn.status == 301
      assert redirected_to(conn, 301) == path

      conn = get(build_conn(), ~p"/tags/#{tag.id}/old-slug")
      assert redirected_to(conn, 301) == path
    end

    test "is not found for an unknown tag", %{conn: conn} do
      assert conn |> get(~p"/tags/#{Revix.Ecto.Base58Id.autogenerate()}") |> response(404)
    end

    test "names the tag and its author as an h-feed", %{conn: conn, path: path} do
      html = conn |> get(path) |> html_response(200)
      doc = doc(html)

      assert doc |> LazyHTML.query(".h-feed > data.p-name") |> LazyHTML.attribute("value") ==
               ["Hiking"]

      assert html =~ "A tag by"
      assert html =~ "Hiking · Revix"
    end

    test "renders the tag's content", %{conn: conn, author: author} do
      tag =
        tag_fixture(%{
          author_uri: author.uri,
          name: "Long",
          content_html: "<p>A <em>long</em> walk</p>"
        })

      html = conn |> get("/tags/#{tag.id}/long") |> html_response(200)
      assert html =~ "A <em>long</em> walk"
    end

    test "lists published entries only, as h-entries", %{
      conn: conn,
      tag: tag,
      path: path,
      author: author
    } do
      place = place_fixture(%{name: "Trailhead Cafe"})
      published = checkin_fixture(%{author_uri: author.uri, place_uri: place.uri})
      draft = draft_post_fixture(%{author_uri: author.uri, name: "Secret draft"})
      entry_tag_fixture(published, tag)
      entry_tag_fixture(draft, tag)

      html = conn |> get(path) |> html_response(200)

      assert html =~ "Trailhead Cafe"
      refute html =~ "Secret draft"
      assert doc(html) |> LazyHTML.query("#tag-entries .h-entry") |> Enum.count() == 1
    end

    test "says when the tag has nothing yet", %{conn: conn, path: path} do
      html = conn |> get(path) |> html_response(200)
      assert html =~ "Nothing has this tag yet."
      refute html =~ ~s(id="map")
    end

    test "lists traces and places, and shows the map", %{
      conn: conn,
      tag: tag,
      path: path,
      author: author
    } do
      place = place_fixture(%{name: "Summit"})
      trace = trace_fixture(%{author_uri: author.uri, name: "Ridge walk"})
      waypoint_fixture(trace, %{place_uri: place.uri})
      trace_tag_fixture(trace, tag)

      doc = conn |> get(path) |> html_response(200) |> doc()

      assert [trace_text] = texts(doc, "#tag-traces a")
      assert trace_text =~ "Ridge walk"
      assert texts(doc, "#tag-places a") == ["Summit"]
      assert LazyHTML.query(doc, "#map") |> Enum.count() == 1
    end

    test "draws every tagged trace on the map", %{
      conn: conn,
      tag: tag,
      path: path,
      author: author
    } do
      traces = for _ <- 1..6, do: trace_fixture(%{author_uri: author.uri})
      for trace <- traces, do: trace_tag_fixture(trace, tag)

      [data] =
        conn
        |> get(path)
        |> html_response(200)
        |> doc()
        |> LazyHTML.query("#map")
        |> LazyHTML.attribute("data-traces")

      gpx_path = &URI.parse(&1).path

      assert data |> Jason.decode!() |> Enum.map(&gpx_path.(&1["url"])) |> Enum.sort() ==
               traces
               |> Enum.map(&gpx_path.(Revix.Uploaders.Gpx.public_url(&1, :file)))
               |> Enum.sort()
    end

    test "links other authors' tags with the same slug, local first", %{conn: conn, path: path} do
      remote_author = person_fixture()
      remote = tag_fixture(%{name: "Hiking", origin: :remote, author_uri: remote_author.uri})
      local = tag_fixture(%{name: "Hiking"})

      doc = conn |> get(path) |> html_response(200) |> doc()

      assert LazyHTML.query(doc, "#tag-others a") |> LazyHTML.attribute("href") ==
               ["/tags/#{local.id}/hiking", "/tags/#{remote.id}/hiking"]
    end

    test "offers its feeds", %{conn: conn, tag: tag, path: path} do
      html = conn |> get(path) |> html_response(200)
      assert html =~ ~s(type="application/atom+xml")
      assert html =~ "/tags/#{tag.id}/feed.atom"
      assert html =~ "/tags/#{tag.id}/feed.rss"
    end

    test "shows the edit link only to the author", %{
      conn: conn,
      tag: tag,
      path: path,
      author: author
    } do
      refute conn |> get(path) |> html_response(200) =~ "/tags/#{tag.id}/edit"

      html = conn |> log_in_person(author) |> get(path) |> html_response(200)
      assert html =~ "/tags/#{tag.id}/edit"
    end

    test "signed-in people get the live feed", %{tag: tag, path: path, author: author} do
      for day <- 1..3 do
        checkin =
          checkin_fixture(%{
            author_uri: author.uri,
            starts_at_utc: DateTime.new!(Date.new!(2026, 1, day), ~T[12:00:00])
          })

        entry_tag_fixture(checkin, tag)
      end

      conn = log_in_person(build_conn(), person_fixture())
      {:ok, view, _html} = live(conn, path)

      assert view |> element("#tag-entries") |> has_element?()

      assert view |> render() |> doc() |> LazyHTML.query("#tag-entries .h-entry") |> Enum.count() ==
               3
    end
  end

  describe "show as GeoJSON" do
    test "pins entry places and trace waypoints", %{
      conn: conn,
      tag: tag,
      path: path,
      author: author
    } do
      cafe = place_fixture(%{name: "Cafe"})
      checkin = checkin_fixture(%{author_uri: author.uri, place_uri: cafe.uri})
      trace = trace_fixture(%{author_uri: author.uri, name: "Ridge walk"})
      waypoint_fixture(trace, %{name: "Lunch"})
      entry_tag_fixture(checkin, tag)
      trace_tag_fixture(trace, tag)

      response = conn |> get(path <> "?_format=geo") |> json_response(200)

      names = response["features"] |> Enum.map(& &1["properties"]["name"]) |> Enum.sort()
      assert names == ["Cafe", "Lunch"]
    end

    test "pins a remote entry's place only for someone who follows its author", %{
      conn: conn,
      tag: tag,
      path: path
    } do
      remote_author = "https://remote.example.com/users/alice"
      faraway = place_fixture(%{name: "Faraway"})

      checkin =
        checkin_fixture(%{origin: :remote, author_uri: remote_author, place_uri: faraway.uri})

      entry_tag_fixture(checkin, tag)
      follower = person_fixture()

      Revix.Repo.insert!(%Revix.Follows.Follow{
        uri: "https://example.com/follows/#{System.unique_integer([:positive])}",
        follower_uri: follower.uri,
        following_uri: remote_author,
        origin: :local,
        accepted_at: ~U[2026-01-01 00:00:00Z]
      })

      geo_names = fn conn ->
        conn
        |> get(path <> "?_format=geo")
        |> json_response(200)
        |> Map.fetch!("features")
        |> Enum.map(& &1["properties"]["name"])
      end

      assert geo_names.(conn) == []
      assert geo_names.(log_in_person(build_conn(), follower)) == ["Faraway"]
    end
  end
end
