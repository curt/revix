defmodule RevixWeb.CheckinControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PlacesFixtures
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.MediaFixtures

  alias Revix.Likes
  alias Revix.Media

  describe "GET /checkins" do
    test "renders checkins index", %{conn: conn} do
      place = place_fixture()
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins")
      assert html_response(conn, 200) =~ place.name
    end

    test "renders empty index when no checkins exist", %{conn: conn} do
      conn = get(conn, ~p"/checkins")
      assert html_response(conn, 200)
    end

    test "author avatar has an alt attribute", %{conn: conn} do
      place = place_fixture()
      author = person_fixture()
      {:ok, author} = Revix.People.update_person_display_name(author, %{display_name: "Henry"})
      checkin_fixture(%{place_uri: place.uri, author_uri: author.uri})

      conn = get(conn, ~p"/checkins")
      assert html_response(conn, 200) =~ ~s(alt="Henry")
    end

    test "author avatar has width and height attributes", %{conn: conn} do
      place = place_fixture()
      author = person_fixture()
      checkin_fixture(%{place_uri: place.uri, author_uri: author.uri})

      conn = get(conn, ~p"/checkins")
      response = html_response(conn, 200)
      assert response =~ ~s(width="64")
      assert response =~ ~s(height="64")
    end

    test "renders checkin dates", %{conn: conn} do
      place = place_fixture()

      checkin_fixture(%{
        place_uri: place.uri,
        starts_at_local: ~N[2026-01-15 10:00:00]
      })

      conn = get(conn, ~p"/checkins")
      assert html_response(conn, 200) =~ "2026-01-15"
    end

    test "returns GeoJSON for geo format", %{conn: conn} do
      place = place_fixture()
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins?_format=geo")
      response = json_response(conn, 200)
      assert response["type"] == "FeatureCollection"
    end

    test "sets the page title", %{conn: conn} do
      conn = get(conn, ~p"/checkins")
      assert html_response(conn, 200) =~ "Check-ins · Revix"
    end

    test "uses the configured site title instead of Revix", %{conn: conn} do
      Revix.Sites.update_site(RevixWeb.CanonicalRoutes.home_url(), %{title: "My Site"})
      conn = get(conn, ~p"/checkins")
      assert html_response(conn, 200) =~ "Check-ins · My Site"
    end

    test "sets the meta description", %{conn: conn} do
      conn = get(conn, ~p"/checkins")
      response = html_response(conn, 200)
      assert response =~ ~s(name="description")
      assert response =~ "Recent check-ins on Revix."
    end

    test "sets x-robots-tag to index, follow", %{conn: conn} do
      conn = get(conn, ~p"/checkins")
      assert get_resp_header(conn, "x-robots-tag") == ["index, follow"]
    end

    test "renders an h1", %{conn: conn} do
      place = place_fixture()
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins")
      assert html_response(conn, 200) =~ "<h1"
    end
  end

  describe "GET /checkins head links" do
    test "includes a self-referential canonical link", %{conn: conn} do
      conn = get(conn, ~p"/checkins")
      response = html_response(conn, 200)
      assert response =~ ~s(rel="canonical")
      assert response =~ ~s(href="#{RevixWeb.CanonicalRoutes.checkins_index_url()}")
    end
  end

  describe "GET /checkins OpenGraph" do
    test "includes og:type, og:title, og:description, og:url meta tags", %{conn: conn} do
      conn = get(conn, ~p"/checkins")
      response = html_response(conn, 200)

      assert response =~ ~s(property="og:type")
      assert response =~ ~s(property="og:title")
      assert response =~ ~s(content="Check-ins")
      assert response =~ ~s(property="og:description")
      assert response =~ ~s(content="Recent check-ins on Revix.")
      assert response =~ ~s(property="og:url")
      assert response =~ ~s(content="#{RevixWeb.CanonicalRoutes.checkins_index_url()}")
    end
  end

  describe "GET /checkins TwitterCard" do
    test "includes twitter:card, twitter:title, twitter:description meta tags", %{conn: conn} do
      conn = get(conn, ~p"/checkins")
      response = html_response(conn, 200)

      assert response =~ ~s(name="twitter:card")
      assert response =~ ~s(content="summary")
      assert response =~ ~s(name="twitter:title")
      assert response =~ ~s(content="Check-ins")
      assert response =~ ~s(name="twitter:description")
      assert response =~ ~s(content="Recent check-ins on Revix.")
    end
  end

  describe "GET /checkins/:id" do
    test "renders checkin show", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ place.name
    end

    test "links the place to OpenStreetMap when it has OSM data", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", osm_type: :node, osm_id: 12345})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      html = html_response(conn, 200) |> LazyHTML.from_document()

      assert html
             |> LazyHTML.query(~s(a[href="https://www.openstreetmap.org/node/12345"]))
             |> LazyHTML.text() =~ "OSM"
    end

    test "puts the OpenStreetMap link right after the map", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", osm_type: :node, osm_id: 12345})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      html = html_response(conn, 200) |> LazyHTML.from_document()

      refute html
             |> LazyHTML.query(~s(#map + a[href="https://www.openstreetmap.org/node/12345"]))
             |> Enum.empty?()
    end

    test "has no OpenStreetMap link when the place has no OSM data", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      refute html_response(conn, 200) =~ "openstreetmap.org/"
    end

    test "redirects to slug URL when slug is missing", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}")
      assert redirected_to(conn, 301) == ~p"/checkins/#{checkin.id}/test-cafe"
    end

    test "redirects to correct slug when slug is wrong", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/wrong-slug")
      assert redirected_to(conn, 301) == ~p"/checkins/#{checkin.id}/test-cafe"
    end

    test "redirects to country slug URL when place has country", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert redirected_to(conn, 301) == "/checkins/#{checkin.id}/us/test-cafe"
    end

    test "renders checkin with country slug URL", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins/#{checkin.id}/us/test-cafe")
      assert html_response(conn, 200) =~ place.name
    end

    test "redirects to country+city slug URL when place has country and city", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert redirected_to(conn, 301) == "/checkins/#{checkin.id}/us/scottsdale/test-cafe"
    end

    test "renders checkin with country+city slug URL", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins/#{checkin.id}/us/scottsdale/test-cafe")
      assert html_response(conn, 200) =~ place.name
    end

    test "redirects to full situation URL when place has country, secondary, and city", %{
      conn: conn
    } do
      place =
        place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale", secondary: "az"})

      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert redirected_to(conn, 301) == "/checkins/#{checkin.id}/us/az/scottsdale/test-cafe"
    end

    test "renders checkin with full situation URL", %{conn: conn} do
      place =
        place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale", secondary: "az"})

      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins/#{checkin.id}/us/az/scottsdale/test-cafe")
      assert html_response(conn, 200) =~ place.name
    end

    test "renders without redirect when place has no slug", %{conn: conn} do
      place = place_fixture(%{slug: nil})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}")
      assert html_response(conn, 200) =~ place.name
    end

    test "renders checkin date and time with timezone", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          starts_at_utc: ~U[2026-02-14 15:00:00Z],
          starts_at_local: ~N[2026-02-14 10:00:00],
          starts_tz: "America/New_York"
        })

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ "2026-02-14"
      assert response =~ "10:00 EST"
    end

    test "renders checkin content", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          content_html: "<p>Great visit!</p>"
        })

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ "Great visit!"
    end

    test "renders nearby places", %{conn: conn} do
      place =
        place_fixture(%{
          slug: "test-cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      nearby =
        place_fixture(%{
          name: "Nearby Spot",
          coordinates: %Geo.Point{coordinates: {-105.001, 40.001}, srid: 4326}
        })

      checkin_fixture(%{place_uri: nearby.uri})

      place_fixture(%{
        name: "Unlisted Spot",
        coordinates: %Geo.Point{coordinates: {-105.002, 40.002}, srid: 4326}
      })

      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ "Nearby Spot"
      assert response =~ "Nearby Places"
      refute response =~ "Unlisted Spot"

      nearby_text =
        response |> LazyHTML.from_document() |> LazyHTML.query("#nearby") |> LazyHTML.text()

      assert nearby_text =~ ~r/Nearby Spot\s+\d{3} m/
    end

    test "displays other checkins for the same place", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri, starts_at_local: ~N[2026-01-10 10:00:00]})

      checkin_fixture(%{
        place_uri: place.uri,
        starts_at_local: ~N[2026-01-20 10:00:00]
      })

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(id="checkins")
      assert response =~ "Other Check-ins"
      assert response =~ "2026-01-20"
    end

    test "excludes current checkin from other checkins list", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          starts_at_local: ~N[2026-01-10 10:00:00]
        })

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      refute html_response(conn, 200) =~ ~s(id="checkins")
    end

    test "returns 404 for nonexistent checkin", %{conn: conn} do
      conn = get(conn, ~p"/checkins/11111111111")
      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
    end

    test "returns 404 for malformed checkin id", %{conn: conn} do
      conn = get(conn, "/checkins/not-valid-id")
      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
    end

    test "returns GeoJSON for geo format", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins/#{checkin.id}?_format=geo")
      response = json_response(conn, 200)
      assert response["type"] == "FeatureCollection"

      focus_feature = Enum.find(response["features"], & &1["properties"]["focus"])
      assert focus_feature["properties"]["name"] == place.name
    end

    test "returns ActivityStreams Event for activity format", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          starts_at_utc: ~U[2026-02-19 15:00:00Z],
          starts_at_local: ~N[2026-02-19 10:00:00],
          starts_tz: "America/New_York"
        })

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/checkins/#{checkin.id}?_format=activity")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "Note"
      assert body["id"] == checkin.uri
      assert body["url"] == checkin.url
      assert body["attributedTo"] == checkin.author_uri
      assert body["startTime"] == "2026-02-19T15:00:00Z"
      assert body["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
      assert body["cc"] == [checkin.author_uri <> "/followers"]

      assert body["@context"] == [
               "https://www.w3.org/ns/activitystreams",
               %{"schema" => "https://schema.org/", "sameAs" => "schema:sameAs"}
             ]

      assert body["tag"] == [%{"type" => "Hashtag", "name" => "#checkin"}]
    end

    test "activity response includes location when checkin has place_uri", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins/#{checkin.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      location = body["location"]
      assert location["id"] == place.uri
      assert location["type"] == "Place"
      assert location["name"] == place.name
      refute Map.has_key?(location, "sameAs")
    end

    test "activity location includes sameAs when place has OSM data", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", osm_type: :way, osm_id: 99999})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins/#{checkin.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      assert body["location"]["sameAs"] == "https://www.openstreetmap.org/way/99999"
    end

    test "activity response includes content when checkin has content", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          content: "Great visit!",
          content_html: "<p>Great visit!</p>"
        })

      conn = get(conn, "/checkins/#{checkin.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      assert body["content"] == "<p>Great visit!</p>"
      assert body["mediaType"] == "text/html"
    end
  end

  describe "GET /checkins/:id tombstoned" do
    test "returns 410 for HTML format", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      {:ok, _} = Revix.Entries.tombstone_entry(checkin)

      conn = get(conn, ~p"/checkins/#{checkin.id}")
      assert conn.status == 410
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
    end

    test "returns 410 for geo format", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      {:ok, _} = Revix.Entries.tombstone_entry(checkin)

      conn = get(conn, "/checkins/#{checkin.id}?_format=geo")
      assert conn.status == 410
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/json"
    end

    test "returns a Tombstone ActivityStreams object for activity format", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      {:ok, _} = Revix.Entries.tombstone_entry(checkin)

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/checkins/#{checkin.id}?_format=activity")

      assert conn.status == 410
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "Tombstone"
      assert body["id"] == checkin.uri
      assert body["formerType"] == "Note"
      assert body["deleted"]
    end
  end

  describe "GET /checkins like counts" do
    test "renders like count for liked checkins", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      scope = person_scope_fixture()

      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")

      conn = get(conn, ~p"/checkins")
      response = html_response(conn, 200)
      assert response =~ "hero-heart"
    end

    test "does not render like icon when count is zero", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins")
      response = html_response(conn, 200)
      # The like icon should not be visible when count is 0
      refute response =~ ~s(hero-heart" class="w-4 h-4 inline)
    end
  end

  describe "GET /checkins/:id comments section" do
    test "renders embedded comment LiveView placeholder", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(id="conversation-signed-out")
    end

    test "the signed-out Comment link returns to this checkin after sign-in", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      path = "/checkins/#{checkin.id}/test-cafe"

      html = conn |> get(path) |> html_response(200)

      assert html =~ ~s(href="/people/signin?return_to=#{URI.encode_www_form(path)}")
    end
  end

  describe "GET /checkins/:id like section" do
    test "embeds the EntryLikeLive LiveView mount stub", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ "like-section"
      assert response =~ "phx-session"
    end
  end

  describe "GET /checkins/:id activity format — attachments" do
    test "includes attachment when checkin has images", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(checkin.id, image.id, 0)

      conn = get(conn, "/checkins/#{checkin.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      assert [attachment] = body["attachment"]
      assert attachment["type"] == "Document"
      assert attachment["mediaType"] == image.content_type
      assert is_binary(attachment["url"])
    end

    test "omits attachment key when checkin has no images", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/checkins/#{checkin.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      refute Map.has_key?(body, "attachment")
    end
  end

  describe "GET /checkins/:id JSON-LD" do
    test "includes unencoded SocialMediaPosting JSON-LD in head", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          starts_at_utc: ~U[2026-02-14 15:00:00Z],
          starts_at_local: ~N[2026-02-14 10:00:00],
          starts_tz: "America/Denver"
        })

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(type="application/ld+json")
      assert response =~ ~s("@type":"SocialMediaPosting")
      assert response =~ ~s("headline":"Check-in at Test Cafe")
      assert response =~ "2026-02-14"
    end

    test "renders content with an unclosed backquote", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri, content: "I love `code"})

      response = conn |> get(~p"/checkins/#{checkin.id}/test-cafe") |> html_response(200)

      assert response =~ ~s("text":"I love `code")
    end

    test "JSON-LD cannot close its script tag", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", name: "</script><script>alert(1)</script>"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)

      refute response =~ "<script>alert(1)"
      assert response =~ Jason.encode!(place.name, escape: :html_safe)
    end

    test "includes unencoded place location in JSON-LD", %{conn: conn} do
      place =
        place_fixture(%{
          name: "Geo Cafe",
          slug: "geo-cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/geo-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s("@type":"GeoCoordinates")
      assert response =~ ~s("latitude":40.0)
      assert response =~ ~s("longitude":-105.0)
    end
  end

  describe "GET /checkins/:id head links" do
    test "includes canonical link with slug URL", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(rel="canonical")
      assert response =~ ~s(href="#{RevixWeb.CanonicalRoutes.checkin_url(checkin)}")
    end

    test "includes activity+json alternate link with slug-free URI", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(rel="alternate")
      assert response =~ ~s(type="application/activity+json")
      assert response =~ ~s(href="#{RevixWeb.CanonicalRoutes.checkin_uri(checkin)}")
    end
  end

  describe "GET /checkins/:id OpenGraph" do
    test "includes og:type, og:title, og:url meta tags", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(property="og:type")
      assert response =~ ~s(property="og:title")
      assert response =~ ~s(content="Check-in at Test Cafe")
      assert response =~ ~s(property="og:url")
    end

    test "includes og:image when checkin has images", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(checkin.id, image.id, 0)

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(property="og:image")
    end

    test "omits og:image when checkin has no images", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      refute html_response(conn, 200) =~ ~s(property="og:image")
    end
  end

  describe "GET /checkins/:id TwitterCard" do
    test "uses summary_large_image and twitter:image when checkin has images", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(checkin.id, image.id, 0)

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(name="twitter:card")
      assert response =~ ~s(content="summary_large_image")
      assert response =~ ~s(name="twitter:image")
    end

    test "uses summary and omits twitter:image when checkin has no images", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(name="twitter:card")
      assert response =~ ~s(content="summary")
      refute response =~ ~s(content="summary_large_image")
      refute response =~ ~s(name="twitter:image")
    end
  end

  describe "GET /checkins/:id page title" do
    test "sets the page title from the place name", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ "Check-in at Test Cafe · Revix"
    end

    test "uses the configured site title instead of Revix", %{conn: conn} do
      Revix.Sites.update_site(RevixWeb.CanonicalRoutes.home_url(), %{title: "My Site"})
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ "Check-in at Test Cafe · My Site"
    end
  end

  describe "GET /checkins/:id meta description" do
    test "sets the meta description from checkin content", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri, content: "Great tacos here."})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(name="description")
      assert response =~ "Great tacos here."
    end

    test "omits the meta description tag when checkin has no content", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri, content: nil})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      refute html_response(conn, 200) =~ ~s(name="description")
    end
  end

  describe "GET /checkins/:id robots" do
    test "sets x-robots-tag to index, follow", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert get_resp_header(conn, "x-robots-tag") == ["index, follow"]
    end
  end

  describe "GET /checkins/:id semantic structure" do
    test "wraps the checkin's own content in an article element", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ "<article"
    end
  end

  describe "GET /checkins/:id inline photos" do
    test "shows a referenced photo in the content and not in the gallery", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      inline = image_fixture(%{alt: "Inline alt", caption_html: "<p>Inline cap</p>"})
      gallery = image_fixture()

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          content_html:
            ~s(<p>Before</p><img src="attachment:#{inline.id}" /><img src="attachment:#{image_fixture().id}" /><p>After</p>)
        })

      {:ok, _} = Media.attach_image_to_entry(checkin.id, inline.id, 0)
      {:ok, _} = Media.attach_image_to_entry(checkin.id, gallery.id, 1)

      doc = conn |> get(~p"/checkins/#{checkin.id}/test-cafe") |> html_response(200)
      doc = LazyHTML.from_document(doc)
      content = LazyHTML.query(doc, ".e-content")

      refute LazyHTML.to_html(content) =~ "attachment:"
      assert content |> LazyHTML.query("figure img[alt='Inline alt']") |> Enum.count() == 1
      assert content |> LazyHTML.query("figcaption") |> LazyHTML.text() =~ "Inline cap"
      assert content |> LazyHTML.query("figure") |> Enum.count() == 1

      gallery_srcs =
        doc
        |> LazyHTML.query(".entry-gallery figure img")
        |> LazyHTML.attribute("src")

      assert [src] = gallery_srcs
      assert src =~ "uploads/images/#{gallery.id}/medium"
    end
  end

  describe "GET /checkins/:id image attachments" do
    test "attachment link uses :large version not :original", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(checkin.id, image.id, 0)

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      html = html_response(conn, 200)

      assert html =~ "uploads/images/#{image.id}/large"
      refute html =~ "uploads/images/#{image.id}/original"
    end

    test "renders no width/height attributes when dimensions have not been captured", %{
      conn: conn
    } do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(checkin.id, image.id, 0)

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      html = html_response(conn, 200)

      attachment_img = extract_attachment_img(html)

      refute attachment_img =~ "width="
      refute attachment_img =~ "height="
      refute attachment_img =~ "srcset="
      refute attachment_img =~ "sizes="
      assert attachment_img =~ "entry-photo"
    end

    test "renders width/height matching the real captured dimensions", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [_image]} =
        Media.create_and_attach_images(checkin.id, checkin.author_uri, [upload])

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      html = html_response(conn, 200)

      attachment_img = extract_attachment_img(html)

      assert attachment_img =~ ~s(width="800")
      assert attachment_img =~ ~s(height="400")

      assert attachment_img =~ "entry-photo"
      assert attachment_img =~ "w-auto"
      refute attachment_img =~ "object-contain"
    end

    test "renders srcset/sizes matching the real captured dimensions", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [image]} =
        Media.create_and_attach_images(checkin.id, checkin.author_uri, [upload])

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      html = html_response(conn, 200)

      attachment_img = extract_attachment_img(html)

      assert attachment_img =~
               "sizes=\"(max-height: 500px) calc(80vh * 800 / 400), (max-width: 800px) 100vw, 800px\""

      assert attachment_img =~ "uploads/images/#{image.id}/medium.jpg"
      assert attachment_img =~ "800w"
      assert attachment_img =~ "uploads/images/#{image.id}/large.jpg"
      assert attachment_img =~ "1200w"
    end
  end

  defp extract_attachment_img(html) do
    [_, after_figure] = String.split(html, "<figure", parts: 2)
    [_, rest] = String.split(after_figure, "<img", parts: 2)
    [img, _] = String.split(rest, ">", parts: 2)
    img
  end

  describe "GET /checkins/:id owner actions" do
    setup :register_and_log_in_person

    test "owner sees re-transform button when checkin has images", %{conn: conn, person: person} do
      {:ok, _} = Revix.People.set_person_role(person, :owner)
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(checkin.id, image.id, 0)

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ "Re-transform photos"
    end

    test "non-owner does not see re-transform button", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(checkin.id, image.id, 0)

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      refute html_response(conn, 200) =~ "Re-transform photos"
    end

    test "owner does not see re-transform button when checkin has no images", %{
      conn: conn,
      person: person
    } do
      {:ok, _} = Revix.People.set_person_role(person, :owner)
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      refute html_response(conn, 200) =~ "Re-transform photos"
    end
  end

  describe "POST /checkins/:id/retransform_images" do
    setup :register_and_log_in_person

    test "owner redirects to checkin with success flash", %{conn: conn, person: person} do
      {:ok, _} = Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = post(conn, ~p"/checkins/#{checkin.id}/retransform_images")
      assert redirected_to(conn) == ~p"/checkins/#{checkin.id}"
      assert conn.assigns.flash["info"] == "Photos re-transformed."
    end

    test "owner re-processes the checkin's photos", %{conn: conn, person: person} do
      {:ok, _} = Revix.People.set_person_role(person, :owner)
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})

      upload = %Plug.Upload{
        path: "test/support/fixtures/test.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [image]} = Revix.Media.create_and_attach_images(checkin.id, person.uri, [upload])
      stale = ~N[2020-01-01 00:00:00]

      image
      |> Ecto.Changeset.change(file: %{file_name: image.file.file_name, updated_at: stale})
      |> Revix.Repo.update!()

      post(conn, ~p"/checkins/#{checkin.id}/retransform_images")

      {:ok, refreshed} = Revix.Media.get_image(image.id)
      assert NaiveDateTime.compare(refreshed.file.updated_at, stale) == :gt
    end

    test "owner retransforms other people's hidden checkins", %{conn: conn, person: person} do
      {:ok, _} = Revix.People.set_person_role(person, :owner)
      checkin = checkin_fixture(%{place_uri: place_fixture().uri, visibility: :followers})

      conn = post(conn, ~p"/checkins/#{checkin.id}/retransform_images")
      assert conn.assigns.flash["info"] == "Photos re-transformed."
    end

    test "non-owner is redirected to home with error", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      conn = post(conn, ~p"/checkins/#{checkin.id}/retransform_images")
      assert redirected_to(conn) == ~p"/"
      assert conn.assigns.flash["error"] == "You do not have permission to access this page."
    end

    test "owner gets error flash for nonexistent checkin", %{conn: conn, person: person} do
      {:ok, _} = Revix.People.set_person_role(person, :owner)
      conn = post(conn, ~p"/checkins/11111111111/retransform_images")
      assert redirected_to(conn) == ~p"/checkins"
      assert conn.assigns.flash["error"] == "Check-in not found."
    end

    test "owner gets error flash for tombstoned checkin", %{conn: conn, person: person} do
      {:ok, _} = Revix.People.set_person_role(person, :owner)
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      {:ok, _} = Revix.Entries.tombstone_entry(checkin)

      conn = post(conn, ~p"/checkins/#{checkin.id}/retransform_images")
      assert redirected_to(conn) == ~p"/checkins"
      assert conn.assigns.flash["error"] == "Check-in has been deleted."
    end
  end

  describe "POST /checkins/:id/retransform_images (unauthenticated)" do
    test "redirects to sign-in", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      conn = post(conn, ~p"/checkins/#{checkin.id}/retransform_images")
      assert redirected_to(conn) =~ "/people/signin"
    end
  end

  describe "GET /checkins/:id microformats" do
    test "root element has h-entry class", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(class="mx-auto max-w-200 h-entry")
    end

    test "u-uid link contains checkin uri", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(class="u-uid")
      assert response =~ checkin.uri
    end

    test "dt-start time element contains ISO 8601 UTC datetime", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          starts_at_utc: ~U[2026-02-14 15:00:00Z]
        })

      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(class="dt-start")
      assert response =~ ~s(datetime="2026-02-14T15:00:00Z")
    end

    test "place link has p-location class", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(class="p-location h-card")
    end

    test "author block has p-author h-card classes", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin = checkin_fixture(%{place_uri: place.uri})
      conn = get(conn, ~p"/checkins/#{checkin.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(class="p-author h-card")
    end
  end

  describe "draft checkin visibility" do
    @draft_fields %{published_at_utc: nil, published_at_local: nil, published_tz: nil}

    defp draft_checkin(author) do
      place = place_fixture(%{slug: "test-cafe"})
      checkin_fixture(Map.merge(@draft_fields, %{place_uri: place.uri, author_uri: author.uri}))
    end

    test "is not found for anonymous visitors in any format", %{conn: conn} do
      checkin = draft_checkin(person_fixture())

      assert get(conn, "/checkins/#{checkin.id}/test-cafe").status == 404
      assert get(conn, "/checkins/#{checkin.id}?_format=geo").status == 404

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/checkins/#{checkin.id}")

      assert conn.status == 404
    end

    test "is not found for a different signed-in person", %{conn: conn} do
      checkin = draft_checkin(person_fixture())
      conn = log_in_person(conn, person_fixture())

      assert get(conn, "/checkins/#{checkin.id}/test-cafe").status == 404
    end

    test "is shown to its author, including the map data", %{conn: conn} do
      author = person_fixture()
      checkin = draft_checkin(author)
      conn = log_in_person(conn, author)

      assert html_response(get(conn, "/checkins/#{checkin.id}/test-cafe"), 200)
      assert get(conn, "/checkins/#{checkin.id}?_format=geo").status == 200
    end

    test "is marked a draft for its author, with Publish and its visibility", %{conn: conn} do
      author = person_fixture()
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(
          Map.merge(@draft_fields, %{
            place_uri: place.uri,
            author_uri: author.uri,
            visibility: :followers
          })
        )

      conn = log_in_person(conn, author)

      html = html_response(get(conn, "/checkins/#{checkin.id}/test-cafe"), 200)

      assert html =~ ~s(class="badge badge-warning badge-sm")
      assert html =~ ~s(id="publish-entry")
      assert html =~ "badge-ghost"
    end

    test "a published checkin is not marked a draft", %{conn: conn} do
      author = person_fixture()
      place = place_fixture(%{slug: "test-cafe"})

      checkin =
        checkin_fixture(%{place_uri: place.uri, author_uri: author.uri, visibility: :followers})

      conn = log_in_person(conn, author)

      html = html_response(get(conn, "/checkins/#{checkin.id}/test-cafe"), 200)

      refute html =~ ~s(class="badge badge-warning badge-sm")
      refute html =~ ~s(id="publish-entry")
      assert html =~ "badge-ghost"
    end
  end

  describe "draft checkin visibility on index" do
    defp index_draft(author, place) do
      checkin_fixture(Map.merge(@draft_fields, %{place_uri: place.uri, author_uri: author.uri}))
    end

    test "hides drafts from anonymous visitors", %{conn: conn} do
      place = place_fixture(%{name: "Secret Bakery"})
      index_draft(person_fixture(), place)

      html = html_response(get(conn, ~p"/checkins"), 200)
      refute html =~ "Secret Bakery"
      refute html =~ "Drafts"
    end

    test "shows the author's drafts with a badge and a link", %{conn: conn} do
      author = person_fixture()
      place = place_fixture(%{name: "Secret Bakery"})
      draft = index_draft(author, place)

      html = html_response(get(log_in_person(conn, author), ~p"/checkins"), 200)
      assert html =~ "Drafts"
      assert html =~ "Secret Bakery"
      assert html =~ "badge-warning"
      assert html =~ ~s(href="/checkins/#{draft.id})
    end

    test "shows a draft's updated date in its own time zone", %{conn: conn} do
      author = person_fixture()

      draft =
        checkin_fixture(
          Map.merge(@draft_fields, %{
            place_uri: place_fixture().uri,
            author_uri: author.uri,
            starts_tz: "America/Denver"
          })
        )

      Revix.Repo.update!(Ecto.Changeset.change(draft, updated_at: ~U[2026-05-27 03:00:00Z]))

      html = html_response(get(log_in_person(conn, author), ~p"/checkins"), 200)
      [time] = html |> LazyHTML.from_document() |> LazyHTML.query("time") |> Enum.to_list()

      assert LazyHTML.text(time) =~ "2026-05-26"
      assert LazyHTML.attribute(time, "data-local-date") == []
    end

    test "hides another person's drafts", %{conn: conn} do
      place = place_fixture(%{name: "Secret Bakery"})
      index_draft(person_fixture(), place)

      html = html_response(get(log_in_person(conn, person_fixture()), ~p"/checkins"), 200)
      refute html =~ "Secret Bakery"
      refute html =~ "Drafts"
    end

    test "leaves drafts out of the map data", %{conn: conn} do
      author = person_fixture()
      index_draft(author, place_fixture(%{name: "Secret Bakery"}))

      response = json_response(get(log_in_person(conn, author), "/checkins?_format=geo"), 200)
      refute Enum.any?(response["features"], &(&1["properties"]["name"] == "Secret Bakery"))
    end

    test "lists a draft separately from a published checkin at the same place", %{conn: conn} do
      author = person_fixture()
      place = place_fixture(%{name: "Shared Cafe"})
      published = checkin_fixture(%{place_uri: place.uri, author_uri: author.uri})
      draft = index_draft(author, place)

      html = html_response(get(log_in_person(conn, author), ~p"/checkins"), 200)
      assert html =~ published.id
      assert html =~ draft.id
    end
  end

  describe "checkin visibility" do
    setup :register_and_log_in_person

    defp visible_checkin(visibility, author, place) do
      checkin_fixture(%{author_uri: author.uri, place_uri: place.uri, visibility: visibility})
    end

    test "GET /checkins index lists only visible checkins per viewer" do
      place = place_fixture()
      other_place = place_fixture()
      author = person_fixture()
      follower = person_fixture()
      {:ok, _} = Revix.Follows.follow(Revix.People.Scope.for_person(follower), author.uri)

      visible_checkin(:public, author, place)
      visible_checkin(:instance, author, place)
      visible_checkin(:followers, author, place)
      visible_checkin(:private, author, other_place)

      # Anonymous: only the public checkin's place shows
      html = html_response(get(build_conn(), ~p"/checkins"), 200)
      assert html =~ place.name
      refute html =~ other_place.name

      # Signed-in non-follower: public + instance, still not private
      conn = log_in_person(build_conn(), person_fixture())
      html = html_response(get(conn, ~p"/checkins"), 200)
      assert html =~ place.name
      refute html =~ other_place.name

      # Follower: followers checkin included (same place, so just assert no leak of private)
      conn = log_in_person(build_conn(), follower)
      html = html_response(get(conn, ~p"/checkins"), 200)
      assert html =~ place.name
      refute html =~ other_place.name
    end

    test "GET /checkins index shows the visibility icon only for the viewer's own checkins" do
      # the index shows one checkin per place, so use distinct places
      me = person_fixture()
      other = person_fixture()

      visible_checkin(:public, me, place_fixture())
      visible_checkin(:private, me, place_fixture())
      visible_checkin(:instance, other, place_fixture())

      conn = log_in_person(build_conn(), me)
      html = html_response(get(conn, ~p"/checkins"), 200)

      # own checkins: icon-only badge, label only in the hover tooltip
      assert html =~ ~s(title="Public")
      assert html =~ ~s(title="Private")
      refute html =~ ~s(>Private</span>)

      # someone else's checkin: no visibility badge at all
      refute html =~ ~s(title="Instance")
    end

    test "GET /checkins/:id shows the visibility badge only to the author" do
      place = place_fixture(%{slug: "badge-cafe"})
      author = person_fixture()
      checkin = visible_checkin(:followers, author, place)

      conn = log_in_person(build_conn(), author)
      html = html_response(get(conn, ~p"/checkins/#{checkin.id}/badge-cafe"), 200)
      assert html =~ ~s(title="Followers")
      assert html =~ ">Followers</span>"

      follower = person_fixture()
      {:ok, _} = Revix.Follows.follow(Revix.People.Scope.for_person(follower), author.uri)
      conn = log_in_person(build_conn(), follower)
      html = html_response(get(conn, ~p"/checkins/#{checkin.id}/badge-cafe"), 200)
      refute html =~ ~s(title="Followers")
    end

    test "GET /checkins/:id returns 404 to anonymous visitors for non-public checkins" do
      place = place_fixture(%{slug: "vis-cafe"})
      author = person_fixture()

      for visibility <- [:instance, :followers, :private] do
        checkin = visible_checkin(visibility, author, place)
        conn = get(build_conn(), ~p"/checkins/#{checkin.id}/vis-cafe")
        assert conn.status == 404, "expected 404 for #{visibility} checkin"
      end
    end

    test "GET /checkins/:id returns 200 to anonymous visitors for public checkins" do
      place = place_fixture(%{slug: "pub-cafe"})
      checkin = visible_checkin(:public, person_fixture(), place)

      conn = get(build_conn(), ~p"/checkins/#{checkin.id}/pub-cafe")
      assert html_response(conn, 200) =~ place.name
    end

    test "GET /checkins/:id activity format returns 404 to anonymous fetchers for non-public checkins" do
      place = place_fixture(%{slug: "act-cafe"})
      checkin = visible_checkin(:followers, person_fixture(), place)

      conn =
        build_conn()
        |> put_req_header("accept", "application/activity+json")
        |> get(~p"/checkins/#{checkin.id}")

      assert conn.status == 404
    end

    test "GET /checkins/:id activity format returns 200 for public checkins" do
      place = place_fixture(%{slug: "act-pub"})
      checkin = visible_checkin(:public, person_fixture(), place)

      conn =
        build_conn()
        |> put_req_header("accept", "application/activity+json")
        |> get(~p"/checkins/#{checkin.id}")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end

    test "GET /checkins/:id returns 200 to a follower for a followers-only checkin, 404 to others",
         %{
           conn: conn,
           scope: scope
         } do
      place = place_fixture(%{slug: "foll-cafe"})
      author = person_fixture()
      {:ok, _} = Revix.Follows.follow(scope, author.uri)
      checkin = visible_checkin(:followers, author, place)

      conn = get(conn, ~p"/checkins/#{checkin.id}/foll-cafe")
      assert html_response(conn, 200) =~ place.name

      other_conn = log_in_person(build_conn(), person_fixture())
      assert get(other_conn, ~p"/checkins/#{checkin.id}").status == 404
    end

    test "GET /checkins/:id returns 200 to the author for a private checkin", %{
      conn: conn,
      person: person
    } do
      place = place_fixture(%{slug: "priv-cafe"})
      checkin = visible_checkin(:private, person, place)

      conn = get(conn, ~p"/checkins/#{checkin.id}/priv-cafe")
      assert html_response(conn, 200) =~ place.name
    end
  end
end
