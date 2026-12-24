defmodule RevixWeb.PlaceControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PlacesFixtures
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures

  describe "GET /places" do
    test "renders places index", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe"})
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/places")
      assert html_response(conn, 200) =~ "Test Cafe"
    end

    test "leaves out places with no checkins or posts", %{conn: conn} do
      place_fixture(%{name: "Unlisted Nook"})

      conn = get(conn, ~p"/places")
      refute html_response(conn, 200) =~ "Unlisted Nook"
    end

    test "renders empty index when no places exist", %{conn: conn} do
      conn = get(conn, ~p"/places")
      assert html_response(conn, 200)
    end

    test "returns GeoJSON for geo format", %{conn: conn} do
      place = place_fixture()
      checkin_fixture(%{place_uri: place.uri})
      place_fixture()

      conn = get(conn, "/places?_format=geo")
      response = json_response(conn, 200)
      assert response["type"] == "FeatureCollection"
      assert length(response["features"]) == 1
    end

    test "sets the page title", %{conn: conn} do
      conn = get(conn, ~p"/places")
      assert html_response(conn, 200) =~ "Places · Revix"
    end

    test "uses the configured site title instead of Revix", %{conn: conn} do
      Revix.Sites.update_site(RevixWeb.CanonicalRoutes.home_url(), %{title: "My Site"})
      conn = get(conn, ~p"/places")
      assert html_response(conn, 200) =~ "Places · My Site"
    end

    test "sets the meta description", %{conn: conn} do
      conn = get(conn, ~p"/places")
      response = html_response(conn, 200)
      assert response =~ ~s(name="description")
      assert response =~ "Browse places on Revix."
    end

    test "sets x-robots-tag to index, follow", %{conn: conn} do
      conn = get(conn, ~p"/places")
      assert get_resp_header(conn, "x-robots-tag") == ["index, follow"]
    end

    test "renders an h1", %{conn: conn} do
      conn = get(conn, ~p"/places")
      assert html_response(conn, 200) =~ "<h1"
    end
  end

  describe "GET /places head links" do
    test "includes a self-referential canonical link", %{conn: conn} do
      conn = get(conn, ~p"/places")
      response = html_response(conn, 200)
      assert response =~ ~s(rel="canonical")
      assert response =~ ~s(href="#{RevixWeb.CanonicalRoutes.places_index_url()}")
    end
  end

  describe "GET /places OpenGraph" do
    test "includes og:type, og:title, og:description, og:url meta tags", %{conn: conn} do
      conn = get(conn, ~p"/places")
      response = html_response(conn, 200)

      assert response =~ ~s(property="og:type")
      assert response =~ ~s(property="og:title")
      assert response =~ ~s(content="Places")
      assert response =~ ~s(property="og:description")
      assert response =~ ~s(content="Browse places on Revix.")
      assert response =~ ~s(property="og:url")
      assert response =~ ~s(content="#{RevixWeb.CanonicalRoutes.places_index_url()}")
    end
  end

  describe "GET /places TwitterCard" do
    test "includes twitter:card, twitter:title, twitter:description meta tags", %{conn: conn} do
      conn = get(conn, ~p"/places")
      response = html_response(conn, 200)

      assert response =~ ~s(name="twitter:card")
      assert response =~ ~s(content="summary")
      assert response =~ ~s(name="twitter:title")
      assert response =~ ~s(content="Places")
      assert response =~ ~s(name="twitter:description")
      assert response =~ ~s(content="Browse places on Revix.")
    end
  end

  describe "GET /places/:id" do
    test "renders place show", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert html_response(conn, 200) =~ "Test Cafe"
    end

    test "links to OpenStreetMap when the place has OSM data", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", osm_type: :way, osm_id: 678})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      html = html_response(conn, 200) |> LazyHTML.from_document()

      assert html
             |> LazyHTML.query(~s(a[href="https://www.openstreetmap.org/way/678"]))
             |> LazyHTML.text() =~ "OSM"
    end

    test "puts the OpenStreetMap link right after the map", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", osm_type: :way, osm_id: 678})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      html = html_response(conn, 200) |> LazyHTML.from_document()

      refute html
             |> LazyHTML.query(~s(#map + a[href="https://www.openstreetmap.org/way/678"]))
             |> Enum.empty?()
    end

    test "redirects to slug URL when slug is missing", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}")
      assert redirected_to(conn, 301) == ~p"/places/#{place.id}/test-cafe"
    end

    test "redirects to correct slug when slug is wrong", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/wrong-slug")
      assert redirected_to(conn, 301) == ~p"/places/#{place.id}/test-cafe"
    end

    test "redirects to country slug URL when place has country", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert redirected_to(conn, 301) == "/places/#{place.id}/us/test-cafe"
    end

    test "renders place with country slug URL", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us"})

      conn = get(conn, "/places/#{place.id}/us/test-cafe")
      assert html_response(conn, 200) =~ "test-cafe"
    end

    test "redirects to country+city slug URL when place has country and city", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert redirected_to(conn, 301) == "/places/#{place.id}/us/scottsdale/test-cafe"
    end

    test "renders place with country+city slug URL", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale"})

      conn = get(conn, "/places/#{place.id}/us/scottsdale/test-cafe")
      assert html_response(conn, 200) =~ "test-cafe"
    end

    test "redirects to full situation URL when place has country, secondary, and city", %{
      conn: conn
    } do
      place =
        place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale", secondary: "az"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert redirected_to(conn, 301) == "/places/#{place.id}/us/az/scottsdale/test-cafe"
    end

    test "renders place with full situation URL", %{conn: conn} do
      place =
        place_fixture(%{slug: "test-cafe", country: "us", city: "scottsdale", secondary: "az"})

      conn = get(conn, "/places/#{place.id}/us/az/scottsdale/test-cafe")
      assert html_response(conn, 200) =~ "test-cafe"
    end

    test "displays checkins section when checkins exist", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      checkin_fixture(%{
        place_uri: place.uri,
        starts_at_local: ~N[2026-01-20 10:00:00]
      })

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(id="checkins")
      assert response =~ "2026-01-20"
    end

    test "hides checkins section when no checkins exist", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      refute html_response(conn, 200) =~ ~s(id="checkins")
    end

    test "displays nearby places", %{conn: conn} do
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

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(id="nearby")
      assert response =~ "Nearby Spot"
      refute response =~ "Unlisted Spot"

      nearby_text =
        response |> LazyHTML.from_document() |> LazyHTML.query("#nearby") |> LazyHTML.text()

      assert nearby_text =~ ~r/Nearby Spot\s+\d{3} m/
    end

    test "owner sees 'Check in' link", %{conn: conn} do
      person = person_fixture()
      Revix.People.set_person_role(person, :owner)
      conn = log_in_person(conn, person)
      place = place_fixture(%{slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ "Check in"
      assert response =~ "/places/#{place.id}/checkins/new"
    end

    test "any signed-in person sees 'Check in', but only the owner sees Edit and Merge", %{
      conn: conn
    } do
      conn = log_in_person(conn, person_fixture())
      place = place_fixture(%{slug: "test-cafe"})

      html = conn |> get(~p"/places/#{place.id}/test-cafe") |> html_response(200)

      assert html =~ ~s(href="/places/#{place.id}/checkins/new")
      refute html =~ ~s(href="/places/#{place.id}/edit")
      refute html =~ ~s(href="/places/#{place.id}/merge")
    end

    test "unauthenticated visitor does not see 'Check in' link", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      refute html_response(conn, 200) =~ "Check in"
    end

    test "returns 404 for nonexistent place", %{conn: conn} do
      conn = get(conn, ~p"/places/11111111111")
      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
    end

    test "returns 404 for malformed place id", %{conn: conn} do
      conn = get(conn, "/places/not-valid-id")
      assert conn.status == 404
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
    end

    test "returns GeoJSON for geo format", %{conn: conn} do
      place = place_fixture()

      conn = get(conn, "/places/#{place.id}?_format=geo")
      response = json_response(conn, 200)
      assert response["type"] == "FeatureCollection"

      focus_feature = Enum.find(response["features"], & &1["properties"]["focus"])
      assert focus_feature["properties"]["name"] == place.name
    end

    test "returns ActivityStreams Place for activity format", %{conn: conn} do
      place = place_fixture(%{name: "Activity Cafe", slug: "activity-cafe"})

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/places/#{place.id}?_format=activity")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"

      body = Jason.decode!(conn.resp_body)
      assert body["type"] == "Place"
      assert body["id"] == place.uri
      assert body["name"] == "Activity Cafe"
      assert body["url"] == place.url

      assert body["@context"] == [
               "https://www.w3.org/ns/activitystreams",
               %{"schema" => "https://schema.org/", "sameAs" => "schema:sameAs"}
             ]
    end

    test "activity response includes coordinates", %{conn: conn} do
      place =
        place_fixture(%{
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      conn = get(conn, "/places/#{place.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      assert body["longitude"] == -105.0
      assert body["latitude"] == 40.0
    end

    test "activity response includes sameAs for OSM place", %{conn: conn} do
      place = place_fixture(%{osm_type: :node, osm_id: 12345})

      conn = get(conn, "/places/#{place.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      assert body["sameAs"] == "https://www.openstreetmap.org/node/12345"
    end

    test "activity response omits sameAs when place has no OSM data", %{conn: conn} do
      place = place_fixture()

      conn = get(conn, "/places/#{place.id}?_format=activity")
      body = Jason.decode!(conn.resp_body)

      refute Map.has_key?(body, "sameAs")
    end
  end

  describe "GET /places/:id JSON-LD" do
    test "includes unencoded Place JSON-LD in head", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(type="application/ld+json")
      assert response =~ ~s("@type":"Place")
      assert response =~ ~s("@type":"BreadcrumbList")
      assert response =~ ~s("name":"Test Cafe")
    end

    test "includes unencoded geo coordinates in JSON-LD", %{conn: conn} do
      place =
        place_fixture(%{
          name: "Geo Cafe",
          slug: "geo-cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      conn = get(conn, ~p"/places/#{place.id}/geo-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s("@type":"GeoCoordinates")
      assert response =~ ~s("latitude":40.0)
      assert response =~ ~s("longitude":-105.0)
    end
  end

  describe "GET /places/:id — posts section" do
    test "renders posts associated with the place", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      post =
        post_fixture(%{
          name: "My Visit",
          published_at_local: ~N[2026-05-10 12:00:00],
          published_tz: "UTC"
        })

      Revix.EntryPlaces.add_place(post.uri, place.uri)

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ "Posts"
      assert response =~ "My Visit"
    end

    test "does not render posts section when no posts are associated", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      refute html_response(conn, 200) =~ ~s(id="posts")
    end

    test "post author avatar has an alt attribute", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      author = person_fixture()

      {:ok, author} =
        Revix.People.update_person_display_name(author, %{display_name: "Grace"})

      post =
        post_fixture(%{
          name: "My Visit",
          author_uri: author.uri,
          published_at_local: ~N[2026-05-10 12:00:00],
          published_tz: "UTC"
        })

      Revix.EntryPlaces.add_place(post.uri, place.uri)

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(alt="Grace")
    end

    test "renders posts above checkins", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      post =
        post_fixture(%{
          name: "Post Here",
          published_at_local: ~N[2026-05-10 12:00:00],
          published_tz: "UTC"
        })

      Revix.EntryPlaces.add_place(post.uri, place.uri)
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      posts_pos = :binary.match(response, "id=\"posts\"") |> elem(0)
      checkins_pos = :binary.match(response, "id=\"checkins\"") |> elem(0)
      assert posts_pos < checkins_pos
    end
  end

  describe "GET /places/:id head links" do
    test "includes canonical link with slug URL", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(rel="canonical")
      assert response =~ ~s(href="#{RevixWeb.CanonicalRoutes.place_url(place)}")
    end

    test "includes activity+json alternate link with slug-free URI", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(rel="alternate")
      assert response =~ ~s(type="application/activity+json")
      assert response =~ ~s(href="#{RevixWeb.CanonicalRoutes.place_uri(place)}")
    end
  end

  describe "GET /places/:id OpenGraph" do
    test "includes og:type, og:title, og:url meta tags", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(property="og:type")
      assert response =~ ~s(property="og:title")
      assert response =~ ~s(content="Test Cafe")
      assert response =~ ~s(property="og:url")
    end

    test "includes og:description when place has content", %{conn: conn} do
      place = place_fixture(%{name: "Desc Cafe", slug: "desc-cafe", content: "A great place."})
      conn = get(conn, ~p"/places/#{place.id}/desc-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(property="og:description")
      assert response =~ ~s(content="A great place.")
    end
  end

  describe "GET /places/:id TwitterCard" do
    test "always uses summary card since places have no image", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(name="twitter:card")
      assert response =~ ~s(content="summary")
      assert response =~ ~s(name="twitter:title")
      assert response =~ ~s(content="Test Cafe")
      refute response =~ ~s(name="twitter:image")
    end
  end

  describe "GET /places/:id page title" do
    test "sets the page title to the place name", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert html_response(conn, 200) =~ "Test Cafe · Revix"
    end

    test "uses the configured site title instead of Revix", %{conn: conn} do
      Revix.Sites.update_site(RevixWeb.CanonicalRoutes.home_url(), %{title: "My Site"})
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert html_response(conn, 200) =~ "Test Cafe · My Site"
    end
  end

  describe "GET /places/:id meta description" do
    test "sets the meta description from place content", %{conn: conn} do
      place =
        place_fixture(%{name: "Desc Cafe", slug: "desc-cafe", content: "A great place to visit."})

      conn = get(conn, ~p"/places/#{place.id}/desc-cafe")
      response = html_response(conn, 200)

      assert response =~ ~s(name="description")
      assert response =~ "A great place to visit."
    end

    test "omits the meta description tag when place has no content", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", content: nil})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      refute html_response(conn, 200) =~ ~s(name="description")
    end
  end

  describe "GET /places/:id robots" do
    test "sets x-robots-tag to index, follow", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert get_resp_header(conn, "x-robots-tag") == ["index, follow"]
    end
  end

  describe "GET /places/:id semantic structure" do
    test "wraps the place's own content in an article element", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert html_response(conn, 200) =~ "<article"
    end
  end

  describe "GET /places/:id microformats" do
    test "root element has h-card class", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(class="mx-auto max-w-7xl h-card")
    end

    test "place name has p-name class", %{conn: conn} do
      place = place_fixture(%{name: "Test Cafe", slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(p-name)
    end

    test "u-uid link contains place uri", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(class="u-uid")
      assert response =~ place.uri
    end

    test "u-url link contains place url", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})
      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      assert html_response(conn, 200) =~ ~s(class="u-url")
    end

    test "shows the address as an h-adr", %{conn: conn} do
      place =
        place_fixture(%{
          slug: "test-cafe",
          street_address: "1 Pearl St",
          locality: "Boulder",
          region: "CO",
          postal_code: "80302",
          country_name: "US"
        })

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")

      adr =
        html_response(conn, 200)
        |> LazyHTML.from_document()
        |> LazyHTML.query(".h-card .p-adr.h-adr")

      for {class, value} <- [
            {"p-street-address", "1 Pearl St"},
            {"p-locality", "Boulder"},
            {"p-region", "CO"},
            {"p-postal-code", "80302"},
            {"p-country-name", "US"}
          ] do
        assert adr |> LazyHTML.query(".#{class}") |> LazyHTML.text() == value
      end

      assert adr |> LazyHTML.text() |> String.split() |> Enum.join(" ") ==
               "1 Pearl St, Boulder, CO, 80302, US"
    end

    test "leaves out the parts of an address the place lacks", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe", locality: "Boulder"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      adr = html_response(conn, 200) |> LazyHTML.from_document() |> LazyHTML.query(".h-adr")

      assert adr |> LazyHTML.query(".p-locality") |> LazyHTML.text() == "Boulder"
      assert adr |> LazyHTML.query(".p-street-address") |> Enum.count() == 0
      assert adr |> LazyHTML.text() |> String.trim() == "Boulder"
    end

    test "has no h-adr without an address", %{conn: conn} do
      place = place_fixture(%{slug: "test-cafe"})

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      refute html_response(conn, 200) =~ "h-adr"
    end

    test "p-latitude and p-longitude data elements present when coordinates exist", %{conn: conn} do
      place =
        place_fixture(%{
          slug: "test-cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      conn = get(conn, ~p"/places/#{place.id}/test-cafe")
      response = html_response(conn, 200)
      assert response =~ ~s(class="p-latitude")
      assert response =~ ~s(class="p-longitude")
      assert response =~ ~s(value="40.0)
      assert response =~ ~s(value="-105.0)
    end
  end
end
