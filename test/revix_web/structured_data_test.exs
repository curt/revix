defmodule RevixWeb.StructuredDataTest do
  use ExUnit.Case, async: true

  alias Revix.Entries.Entry
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.Media.EntryImage
  alias Revix.Media.Image
  alias Revix.Media.ImageDimension
  alias Revix.People.Person
  alias Revix.Places.Place
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.StructuredData

  # ── place_json_ld/1 ───────────────────────────────────────────────────────────

  describe "place_json_ld/1" do
    test "returns a WebPage whose mainEntity is the Place" do
      url = "http://example.com/places/aaaaaaaaaaa/us/test-cafe"
      place = place(%{name: "Test Cafe", url: url})
      result = StructuredData.place_json_ld(place)

      assert result["@context"] == "https://schema.org"
      assert result["@type"] == "WebPage"
      assert result["name"] == "Test Cafe"
      assert result["url"] == url
      assert result["mainEntity"]["@type"] == "Place"
      assert result["mainEntity"]["name"] == "Test Cafe"
      assert result["mainEntity"]["url"] == url
      refute Map.has_key?(result["mainEntity"], "@context")
    end

    test "identifies the Place by its URI" do
      place = place(%{uri: "http://example.com/places/zzzzzzzzzzz"})
      assert place_node(place)["@id"] == "http://example.com/places/zzzzzzzzzzz"
    end

    test "has a breadcrumb from the places index to the place" do
      place = place(%{name: "Test Cafe", url: "http://example.com/places/aaaaaaaaaaa/us/cafe"})

      assert StructuredData.place_json_ld(place)["breadcrumb"] == %{
               "@type" => "BreadcrumbList",
               "itemListElement" => [
                 %{
                   "@type" => "ListItem",
                   "position" => 1,
                   "name" => "Places",
                   "item" => CanonicalRoutes.places_index_url()
                 },
                 %{
                   "@type" => "ListItem",
                   "position" => 2,
                   "name" => "Test Cafe",
                   "item" => "http://example.com/places/aaaaaaaaaaa/us/cafe"
                 }
               ]
             }
    end

    test "includes GeoCoordinates when place has coordinates" do
      place =
        place(%{
          name: "Geo Cafe",
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}
        })

      result = place_node(place)

      assert result["geo"]["@type"] == "GeoCoordinates"
      assert result["geo"]["latitude"] == 40.0
      assert result["geo"]["longitude"] == -105.0
    end

    test "longitude and latitude are not swapped" do
      place =
        place(%{
          coordinates: %Geo.Point{coordinates: {-105.123, 40.456}, srid: 4326}
        })

      result = place_node(place)

      assert result["geo"]["latitude"] == 40.456
      assert result["geo"]["longitude"] == -105.123
    end

    test "omits geo when place has no coordinates" do
      place = place(%{coordinates: nil})
      result = place_node(place)

      refute Map.has_key?(result, "geo")
    end

    test "includes sameAs OSM URL when place has osm_type and osm_id" do
      place = place(%{osm_type: :node, osm_id: 12345})
      result = place_node(place)

      assert result["sameAs"] == "https://www.openstreetmap.org/node/12345"
    end

    test "omits sameAs when place has no OSM data" do
      place = place(%{osm_type: nil, osm_id: nil})
      result = place_node(place)

      refute Map.has_key?(result, "sameAs")
    end
  end

  # ── checkin_json_ld/1 ─────────────────────────────────────────────────────────

  describe "place_json_ld/1 address and description" do
    test "includes the address as a PostalAddress" do
      place =
        place(%{
          street_address: "1 Pearl St",
          locality: "Boulder",
          region: "CO",
          postal_code: "80302",
          country_name: "US"
        })

      assert place_node(place)["address"] == %{
               "@type" => "PostalAddress",
               "streetAddress" => "1 Pearl St",
               "addressLocality" => "Boulder",
               "addressRegion" => "CO",
               "postalCode" => "80302",
               "addressCountry" => "US"
             }
    end

    test "omits the address when the place has none" do
      refute Map.has_key?(place_node(place(%{})), "address")
    end

    test "includes the content as the description" do
      place = place(%{content: "A cozy spot."})
      assert place_node(place)["description"] == "A cozy spot."
    end

    test "omits the description without content" do
      refute Map.has_key?(place_node(place(%{})), "description")
    end
  end

  describe "checkin_json_ld/1" do
    test "returns a SocialMediaPosting with headline, datePublished, and url" do
      p = place(%{name: "The Spot", slug: "the-spot"})

      checkin =
        checkin(%{
          id: "bbbbbbbbbbb",
          place: p,
          starts_at_utc: ~U[2026-02-14 15:00:00Z],
          published_at_utc: ~U[2026-02-14 15:05:00Z]
        })

      result = StructuredData.checkin_json_ld(checkin)

      assert result["@context"] == "https://schema.org"
      assert result["@type"] == "SocialMediaPosting"
      assert result["datePublished"] == "2026-02-14T15:05:00Z"
      assert result["url"] =~ "/checkins/bbbbbbbbbbb/the-spot"
      assert result["mainEntityOfPage"] == result["url"]
    end

    test "is not an Event" do
      result = StructuredData.checkin_json_ld(checkin(%{}))

      for key <- ~w(startDate endDate organizer location name) do
        refute Map.has_key?(result, key)
      end
    end

    test "returns nil for a draft" do
      assert StructuredData.checkin_json_ld(checkin(%{published_at_utc: nil})) == nil
    end

    test "includes dateModified when the checkin was modified" do
      checkin = checkin(%{modified_at_utc: ~U[2026-03-01 09:30:00Z]})
      assert StructuredData.checkin_json_ld(checkin)["dateModified"] == "2026-03-01T09:30:00Z"
    end

    test "omits dateModified when the checkin was never modified" do
      refute Map.has_key?(StructuredData.checkin_json_ld(checkin(%{})), "dateModified")
    end

    test "includes the content as plain text, without markdown or HTML" do
      checkin = checkin(%{content: "Great *coffee*.\n\n<script>alert(1)</script>"})
      assert StructuredData.checkin_json_ld(checkin)["text"] == "Great coffee."
    end

    test "omits text when the content has no paragraph text" do
      checkin = checkin(%{content: "# Just a heading"})
      refute Map.has_key?(StructuredData.checkin_json_ld(checkin), "text")
    end

    test "omits text without content" do
      refute Map.has_key?(StructuredData.checkin_json_ld(checkin(%{content: nil})), "text")
    end

    test "lists the :large URL of every image" do
      second_image = entry_image("b.jpg")
      second_image = %{second_image | image: %{second_image.image | id: "jjjjjjjjjjj"}}
      checkin = checkin(%{entry_images: [entry_image("a.jpg"), second_image]})
      [first, second] = StructuredData.checkin_json_ld(checkin)["image"]

      assert first =~ "iiiiiiiiiii" and first =~ "large"
      assert second =~ "jjjjjjjjjjj" and second =~ "large"
    end

    test "omits image without images" do
      refute Map.has_key?(StructuredData.checkin_json_ld(checkin(%{})), "image")
    end

    test "includes the place's address in contentLocation" do
      p = place(%{name: "The Spot", street_address: "1 Pearl St", locality: "Boulder"})
      result = StructuredData.checkin_json_ld(checkin(%{place: p}))

      assert result["contentLocation"]["address"] == %{
               "@type" => "PostalAddress",
               "streetAddress" => "1 Pearl St",
               "addressLocality" => "Boulder"
             }
    end

    test "omits the address when the place has none" do
      result = StructuredData.checkin_json_ld(checkin(%{}))
      refute Map.has_key?(result["contentLocation"], "address")
    end

    test "headline is 'Checkin at Place Name' when place is loaded" do
      checkin = checkin(%{place: place(%{name: "Mountain View"})})
      result = StructuredData.checkin_json_ld(checkin)
      assert result["headline"] == "Check-in at Mountain View"
    end

    test "headline is 'Checkin' when place is nil" do
      checkin = checkin(%{place: nil})
      result = StructuredData.checkin_json_ld(checkin)
      assert result["headline"] == "Check-in"
    end

    test "includes contentLocation with name and geo when place has coordinates" do
      p =
        place(%{
          name: "The Spot",
          coordinates: %Geo.Point{coordinates: {-104.0, 39.0}, srid: 4326}
        })

      checkin = checkin(%{place: p})
      result = StructuredData.checkin_json_ld(checkin)

      assert result["contentLocation"]["@type"] == "Place"
      assert result["contentLocation"]["name"] == "The Spot"
      assert result["contentLocation"]["geo"]["latitude"] == 39.0
      assert result["contentLocation"]["geo"]["longitude"] == -104.0
    end

    test "includes contentLocation without geo when place has no coordinates" do
      p = place(%{name: "The Spot", coordinates: nil})
      checkin = checkin(%{place: p})
      result = StructuredData.checkin_json_ld(checkin)

      assert result["contentLocation"]["name"] == "The Spot"
      refute Map.has_key?(result["contentLocation"], "geo")
    end

    test "includes sameAs in contentLocation when place has OSM data" do
      p = place(%{name: "The Spot", osm_type: :relation, osm_id: 77777})
      checkin = checkin(%{place: p})
      result = StructuredData.checkin_json_ld(checkin)

      assert result["contentLocation"]["sameAs"] == "https://www.openstreetmap.org/relation/77777"
    end

    test "omits sameAs from contentLocation when place has no OSM data" do
      p = place(%{name: "The Spot", osm_type: nil, osm_id: nil})
      checkin = checkin(%{place: p})
      result = StructuredData.checkin_json_ld(checkin)

      refute Map.has_key?(result["contentLocation"], "sameAs")
    end

    test "identifies the contentLocation place by its URI and URL" do
      p = place(%{uri: "http://example.com/places/zzzzzzzzzzz", url: "http://example.com/p/z"})
      location = StructuredData.checkin_json_ld(checkin(%{place: p}))["contentLocation"]

      assert location["@id"] == "http://example.com/places/zzzzzzzzzzz"
      assert location["url"] == "http://example.com/p/z"
    end

    test "omits contentLocation when place is nil" do
      checkin = checkin(%{place: nil})
      result = StructuredData.checkin_json_ld(checkin)
      refute Map.has_key?(result, "contentLocation")
    end

    test "includes author with display_name and url when author is loaded" do
      author =
        person(%{
          display_name: "Alice Example",
          username: "alice",
          url: "http://example.com/@alice"
        })

      checkin = checkin(%{author: author})
      result = StructuredData.checkin_json_ld(checkin)

      assert result["author"]["@type"] == "Person"
      assert result["author"]["name"] == "Alice Example"
      assert result["author"]["url"] == "http://example.com/@alice"
    end

    test "falls back to username when display_name is nil" do
      author = person(%{display_name: nil, username: "alice"})
      checkin = checkin(%{author: author})
      result = StructuredData.checkin_json_ld(checkin)

      assert result["author"]["name"] == "alice"
    end

    test "falls back to username when display_name is empty string" do
      author = person(%{display_name: "", username: "alice"})
      checkin = checkin(%{author: author})
      result = StructuredData.checkin_json_ld(checkin)

      assert result["author"]["name"] == "alice"
    end

    test "omits url from author when author url is nil" do
      author = person(%{display_name: "Alice Example", url: nil})
      checkin = checkin(%{author: author})
      result = StructuredData.checkin_json_ld(checkin)

      refute Map.has_key?(result["author"], "url")
    end

    test "omits author when author is nil" do
      checkin = checkin(%{author: nil})
      result = StructuredData.checkin_json_ld(checkin)
      refute Map.has_key?(result, "author")
    end
  end

  # ── post_json_ld/1 ────────────────────────────────────────────────────────────

  describe "post_json_ld/1" do
    test "returns nil when published_at_utc is nil" do
      p = post(%{published_at_utc: nil})
      assert StructuredData.post_json_ld(p) == nil
    end

    test "returns BlogPosting with correct context, type, datePublished, and url" do
      p =
        post(%{
          id: "ccccccccccc",
          published_at_utc: ~U[2026-05-10 14:00:00Z],
          published_at_local: ~N[2026-05-10 10:00:00],
          name: "My Post"
        })

      result = StructuredData.post_json_ld(p)

      assert result["@context"] == "https://schema.org"
      assert result["@type"] == "BlogPosting"
      assert result["datePublished"] == "2026-05-10T14:00:00Z"
      assert result["url"] =~ "/posts/ccccccccccc"
    end

    test "includes headline when name is present" do
      p = post(%{name: "My Great Post"})
      result = StructuredData.post_json_ld(p)
      assert result["headline"] == "My Great Post"
    end

    test "omits headline when name is nil" do
      p = post(%{name: nil})
      result = StructuredData.post_json_ld(p)
      refute Map.has_key?(result, "headline")
    end

    test "omits headline when name is empty string" do
      p = post(%{name: ""})
      result = StructuredData.post_json_ld(p)
      refute Map.has_key?(result, "headline")
    end

    test "includes author with display_name and url when author is loaded" do
      author =
        person(%{display_name: "Bob Writer", username: "bob", url: "http://example.com/@bob"})

      p = post(%{author: author})
      result = StructuredData.post_json_ld(p)

      assert result["author"]["@type"] == "Person"
      assert result["author"]["name"] == "Bob Writer"
      assert result["author"]["url"] == "http://example.com/@bob"
    end

    test "falls back to username when display_name is nil" do
      author = person(%{display_name: nil, username: "bob"})
      p = post(%{author: author})
      result = StructuredData.post_json_ld(p)

      assert result["author"]["name"] == "bob"
    end

    test "omits url from author when author url is nil" do
      author = person(%{display_name: "Bob Writer", url: nil})
      p = post(%{author: author})
      result = StructuredData.post_json_ld(p)

      refute Map.has_key?(result["author"], "url")
    end

    test "omits author when author is nil" do
      p = post(%{author: nil})
      result = StructuredData.post_json_ld(p)
      refute Map.has_key?(result, "author")
    end

    test "includes description when summary is present" do
      p = post(%{summary: "A short summary."})
      result = StructuredData.post_json_ld(p)
      assert result["description"] == "A short summary."
    end

    test "omits description when summary is nil" do
      p = post(%{summary: nil})
      result = StructuredData.post_json_ld(p)
      refute Map.has_key?(result, "description")
    end

    test "identifies each contentLocation place by its URI" do
      ep = entry_place(place(%{uri: "http://example.com/places/zzzzzzzzzzz"}))
      [location] = StructuredData.post_json_ld(post(%{entry_places: [ep]}))["contentLocation"]
      assert location["@id"] == "http://example.com/places/zzzzzzzzzzz"
    end

    test "omits contentLocation when post has no places" do
      p = post(%{entry_places: []})
      result = StructuredData.post_json_ld(p)
      refute Map.has_key?(result, "contentLocation")
    end

    test "includes contentLocation list when post has one place" do
      ep = entry_place(place(%{name: "The Library"}))
      p = post(%{entry_places: [ep]})
      result = StructuredData.post_json_ld(p)

      assert [location] = result["contentLocation"]
      assert location["@type"] == "Place"
      assert location["name"] == "The Library"
    end

    test "includes contentLocation list when post has multiple places" do
      ep1 = entry_place(place(%{name: "First Stop"}))
      ep2 = entry_place(place(%{name: "Second Stop"}))
      p = post(%{entry_places: [ep1, ep2]})
      result = StructuredData.post_json_ld(p)

      assert length(result["contentLocation"]) == 2
      names = Enum.map(result["contentLocation"], & &1["name"])
      assert "First Stop" in names
      assert "Second Stop" in names
    end

    test "contentLocation includes geo and sameAs from place" do
      pl =
        place(%{
          name: "Geo Spot",
          coordinates: %Geo.Point{coordinates: {-104.0, 39.0}, srid: 4326},
          osm_type: :way,
          osm_id: 99999
        })

      p = post(%{entry_places: [entry_place(pl)]})
      result = StructuredData.post_json_ld(p)

      [location] = result["contentLocation"]
      assert location["geo"]["latitude"] == 39.0
      assert location["sameAs"] == "https://www.openstreetmap.org/way/99999"
    end
  end

  describe "post_json_ld/1 images and dates" do
    test "lists the :large URL of every image" do
      p = post(%{entry_images: [entry_image("a.jpg")]})
      assert [url] = StructuredData.post_json_ld(p)["image"]
      assert url =~ "large"
    end

    test "omits image without images" do
      refute Map.has_key?(StructuredData.post_json_ld(post(%{})), "image")
    end

    test "includes dateModified when the post was modified" do
      p = post(%{modified_at_utc: ~U[2026-05-11 08:00:00Z]})
      assert StructuredData.post_json_ld(p)["dateModified"] == "2026-05-11T08:00:00Z"
    end

    test "uses its url as mainEntityOfPage" do
      result = StructuredData.post_json_ld(post(%{}))
      assert result["mainEntityOfPage"] == result["url"]
    end

    test "keeps the headline to 110 characters" do
      result = StructuredData.post_json_ld(post(%{name: String.duplicate("word ", 40)}))
      assert String.length(result["headline"]) <= 110
      assert String.starts_with?(result["headline"], "word word")
    end

    test "keeps a 100-character headline whole" do
      name = String.duplicate("abcd ", 20) |> String.trim()
      assert StructuredData.post_json_ld(post(%{name: name}))["headline"] == name
    end

    test "keeps a short headline whole" do
      assert StructuredData.post_json_ld(post(%{name: "My Post"}))["headline"] == "My Post"
    end

    test "ends a cut headline at a word with an ellipsis" do
      name = String.duplicate("word ", 40) |> String.trim()
      headline = StructuredData.post_json_ld(post(%{name: name}))["headline"]

      assert headline == String.duplicate("word ", 21) <> "..."
    end

    test "keeps a 110-character headline whole" do
      name = String.duplicate("abcdefghi ", 11) |> String.trim() |> Kernel.<>("j")
      assert String.length(name) == 110
      assert StructuredData.post_json_ld(post(%{name: name}))["headline"] == name
    end

    test "fills a cut headline to exactly 110 characters with the ellipsis" do
      words = String.duplicate("a", 100) <> " bcdef"
      headline = StructuredData.post_json_ld(post(%{name: words <> " g tail"}))["headline"]

      assert headline == words <> " ..."
      assert String.length(headline) == 110
    end

    test "drops a word that would push a cut headline past 110 characters" do
      name = String.duplicate("a", 100) <> " bcdefg tail"

      assert StructuredData.post_json_ld(post(%{name: name}))["headline"] ==
               String.duplicate("a", 100) <> " ..."
    end

    test "cuts a first word too long for the headline mid-word" do
      name = String.duplicate("a", 120) <> " tail"
      headline = StructuredData.post_json_ld(post(%{name: name}))["headline"]

      assert headline == String.duplicate("a", 106) <> " ..."
    end

    test "keeps a headline that looks like Markdown as written" do
      for name <- ["1. Intro", "> quoted", "a_b_c and *x*", "I love `code"] do
        assert StructuredData.post_json_ld(post(%{name: name}))["headline"] == name
      end
    end
  end

  describe "person_json_ld/1" do
    test "includes the username as alternateName and the summary as description" do
      result = StructuredData.person_json_ld(person(%{username: "alice", summary: "Hiker."}))

      assert result["mainEntity"]["alternateName"] == "@alice"
      assert result["mainEntity"]["description"] == "Hiker."
    end

    test "gives the Markdown summary as plain text" do
      person = person(%{summary: "**Hiker** in [Boulder](https://example.com)."})
      result = StructuredData.person_json_ld(person)

      assert result["mainEntity"]["description"] == "Hiker in Boulder."
    end

    test "omits alternateName and description when absent" do
      result = StructuredData.person_json_ld(person(%{username: nil, summary: nil}))

      refute Map.has_key?(result["mainEntity"], "alternateName")
      refute Map.has_key?(result["mainEntity"], "description")
    end
  end

  describe "trace_og/1 and trace_description/1" do
    test "returns og:type article, og:title, og:url, and og:description" do
      trace = trace(%{id: "ttttttttttt", name: "Flagstaff loop"})
      og = StructuredData.trace_og(trace)

      assert {"og:type", "article"} in og
      assert {"og:title", "Flagstaff loop"} in og
      assert {"og:url", url} = List.keyfind(og, "og:url", 0)
      assert String.ends_with?(url, "/traces/ttttttttttt")
      assert {"og:description", StructuredData.trace_description(trace)} in og
    end

    test "describes the distance, author, and day recorded" do
      trace = trace(%{distance_meters: 12_345.0, starts_at_local: ~N[2026-11-30 16:00:00]})

      assert StructuredData.trace_description(trace) ==
               "A 12.3 km trace recorded by A Person on 2026-11-30."
    end

    test "names the author by username without a display name" do
      trace = trace(%{author: person(%{display_name: nil, username: "ada"})})
      assert StructuredData.trace_description(trace) =~ "recorded by ada on"
    end

    test "leaves out an author with neither a display name nor a username" do
      trace = trace(%{author: person(%{display_name: "", username: nil})})
      assert StructuredData.trace_description(trace) =~ ~r/trace recorded on \d/
    end

    test "leaves out an author whose username is blank" do
      trace = trace(%{author: person(%{display_name: nil, username: ""})})
      assert StructuredData.trace_description(trace) =~ ~r/trace recorded on \d/
    end

    test "leaves out the author when there is none" do
      trace =
        trace(%{author: nil, distance_meters: 800.0, starts_at_local: ~N[2026-11-30 16:00:00]})

      assert StructuredData.trace_description(trace) == "A 800 m trace recorded on 2026-11-30."
    end

    test "dates an overnight trace by the day it started" do
      trace =
        trace(%{
          starts_at_local: ~N[2026-11-29 22:00:00],
          ends_at_local: ~N[2026-11-30 02:00:00]
        })

      assert StructuredData.trace_description(trace) =~ "on 2026-11-29."
    end

    test "leaves out the distance of a trace with none" do
      trace = trace(%{distance_meters: 0.0, starts_at_local: ~N[2026-11-30 16:00:00]})

      assert StructuredData.trace_description(trace) ==
               "A trace recorded by A Person on 2026-11-30."
    end

    test "leaves out both the distance and the author when it has neither" do
      trace =
        trace(%{author: nil, distance_meters: 0.0, starts_at_local: ~N[2026-11-30 16:00:00]})

      assert StructuredData.trace_description(trace) == "A trace recorded on 2026-11-30."
    end

    test "keeps the distance of a trace under a meter" do
      trace = trace(%{distance_meters: 0.4})
      assert StructuredData.trace_description(trace) =~ ~r/^A 0 m trace/
    end
  end

  describe "traces_index_og/1" do
    test "returns og:type website, og:title Traces, og:url, and the index description" do
      og = StructuredData.traces_index_og("Trailhead")

      assert {"og:type", "website"} in og
      assert {"og:title", "Traces"} in og
      assert {"og:url", url} = List.keyfind(og, "og:url", 0)
      assert String.ends_with?(url, "/traces")
      assert {"og:description", "GPS traces recorded on Trailhead."} in og

      assert StructuredData.index_description(:traces, "Trailhead") ==
               "GPS traces recorded on Trailhead."
    end
  end

  # ── Helpers ───────────────────────────────────────────────────────────────────

  defp place_node(place), do: StructuredData.place_json_ld(place)["mainEntity"]

  defp place(attrs) do
    defaults = %{
      id: "aaaaaaaaaaa",
      name: "A Place",
      slug: "a-place",
      uri: "http://example.com/places/aaaaaaaaaaa",
      url: "http://example.com/places/aaaaaaaaaaa",
      coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326},
      osm_type: nil,
      osm_id: nil,
      content: nil,
      content_html: nil
    }

    struct(Place, Map.merge(defaults, attrs))
  end

  defp trace(attrs) do
    defaults = %{
      id: "ttttttttttt",
      name: "A Trace",
      author: person(%{}),
      distance_meters: 5000.0,
      starts_at_local: ~N[2026-01-01 11:00:00],
      ends_at_local: ~N[2026-01-01 12:00:00]
    }

    struct(Revix.Traces.Trace, Map.merge(defaults, attrs))
  end

  defp person(attrs) do
    defaults = %{
      id: "ppppppppppp",
      display_name: "A Person",
      username: "aperson",
      uri: "http://example.com/people/ppppppppppp",
      url: "http://example.com/@aperson"
    }

    struct(Person, Map.merge(defaults, attrs))
  end

  defp checkin(attrs) do
    p = Map.get(attrs, :place, place(%{}))

    defaults = %{
      id: "ccccccccccc",
      type: :checkin,
      uri: "http://example.com/checkins/ccccccccccc",
      url: "http://example.com/checkins/ccccccccccc",
      author_uri: "http://example.com/people/ppppppppppp",
      place_uri: p && p.uri,
      place: p,
      author: person(%{}),
      starts_at_utc: ~U[2026-01-01 12:00:00Z],
      published_at_utc: ~U[2026-01-01 12:00:00Z],
      modified_at_utc: nil,
      name: nil,
      content: nil,
      summary: nil,
      entry_images: []
    }

    struct(Entry, Map.merge(defaults, attrs))
  end

  defp post(attrs) do
    defaults = %{
      id: "ppppppppppp",
      type: :post,
      uri: "http://example.com/posts/ppppppppppp",
      url: "http://example.com/posts/ppppppppppp",
      author_uri: "http://example.com/people/qqqqqqqqqqq",
      author: person(%{}),
      published_at_utc: ~U[2026-05-10 14:00:00Z],
      published_at_local: ~N[2026-05-10 10:00:00],
      modified_at_utc: nil,
      name: "My Post",
      content: nil,
      summary: nil,
      entry_places: [],
      entry_images: []
    }

    struct(Entry, Map.merge(defaults, attrs))
  end

  defp entry_place(%Place{} = place) do
    struct(EntryPlace, %{
      entry_uri: "http://example.com/posts/ppppppppppp",
      place_uri: place.uri,
      place: place
    })
  end

  defp entry_image(file_name) do
    image = struct(Image, %{id: "iiiiiiiiiii", file: file_name})
    struct(EntryImage, %{image_id: image.id, image: image, position: 0})
  end

  defp entry_image_with_dimensions(dimensions) do
    ei = entry_image("large.jpg")
    %{ei | image: %{ei.image | dimensions: dimensions}}
  end

  defp dimension(version, width, height),
    do: %ImageDimension{version: version, width: width, height: height}

  defp og_image_size_tags(og_tags),
    do: Enum.filter(og_tags, fn {k, _} -> k in ["og:image:width", "og:image:height"] end)

  # ── place_og/1 ────────────────────────────────────────────────────────────────

  describe "place_og/1" do
    test "returns og:type place, og:title, og:url" do
      pl = place(%{name: "Test Cafe", id: "aaaaaaaaaaa", slug: "test-cafe"})
      result = StructuredData.place_og(pl)

      assert {"og:type", "place"} in result
      assert {"og:title", "Test Cafe"} in result
      assert Enum.any?(result, fn {k, v} -> k == "og:url" and v =~ "/places/aaaaaaaaaaa" end)
    end

    test "includes og:description when content is present" do
      pl = place(%{content: "A lovely café."})
      result = StructuredData.place_og(pl)
      assert {"og:description", "A lovely café."} in result
    end

    test "truncates og:title to SEO-friendly length" do
      long_name = String.duplicate("Brilliant Scenic Destination ", 4)
      pl = place(%{name: long_name})
      result = StructuredData.place_og(pl)
      {_, og_title} = Enum.find(result, fn {k, _} -> k == "og:title" end)

      assert String.length(og_title) <= 60
      assert String.ends_with?(og_title, " ...")
    end

    test "omits og:description when content is nil" do
      pl = place(%{content: nil})
      result = StructuredData.place_og(pl)
      refute Enum.any?(result, fn {k, _} -> k == "og:description" end)
    end

    test "does not include og:image" do
      pl = place(%{})
      result = StructuredData.place_og(pl)
      refute Enum.any?(result, fn {k, _} -> k == "og:image" end)
    end
  end

  # ── checkin_og/1 ──────────────────────────────────────────────────────────────

  describe "checkin_og/1" do
    test "returns og:type article, og:title with place name, og:url" do
      c = checkin(%{place: place(%{name: "Mountain View"})})
      result = StructuredData.checkin_og(c)

      assert {"og:type", "article"} in result
      assert {"og:title", "Check-in at Mountain View"} in result
      assert Enum.any?(result, fn {k, v} -> k == "og:url" and v =~ "/checkins/" end)
    end

    test "og:title is 'Checkin' when place is nil" do
      c = checkin(%{place: nil})
      result = StructuredData.checkin_og(c)
      assert {"og:title", "Check-in"} in result
    end

    test "includes og:description when content is present" do
      c = checkin(%{content: "Nice spot!"})
      result = StructuredData.checkin_og(c)
      assert {"og:description", "Nice spot!"} in result
    end

    test "truncates og:description to SEO-friendly length" do
      long_content = String.duplicate("A detailed and insightful checkin note ", 8)
      c = checkin(%{content: long_content})
      result = StructuredData.checkin_og(c)
      {_, og_description} = Enum.find(result, fn {k, _} -> k == "og:description" end)

      assert String.length(og_description) <= 160
      assert String.ends_with?(og_description, " ...")
    end

    test "omits og:description when content is nil" do
      c = checkin(%{content: nil})
      result = StructuredData.checkin_og(c)
      refute Enum.any?(result, fn {k, _} -> k == "og:description" end)
    end

    test "includes og:image when entry_images is non-empty" do
      ei = entry_image("large.jpg")
      c = checkin(%{entry_images: [ei]})
      result = StructuredData.checkin_og(c)
      assert Enum.any?(result, fn {k, _} -> k == "og:image" end)
    end

    test "omits og:image when entry_images is empty" do
      c = checkin(%{entry_images: []})
      result = StructuredData.checkin_og(c)
      refute Enum.any?(result, fn {k, _} -> k == "og:image" end)
    end

    test "follows og:image with the :large version's width and height" do
      ei =
        entry_image_with_dimensions([
          dimension(:medium, 800, 600),
          dimension(:large, 1200, 900)
        ])

      result = StructuredData.checkin_og(checkin(%{entry_images: [ei]}))
      keys = Enum.map(result, &elem(&1, 0))

      assert og_image_size_tags(result) == [
               {"og:image:width", "1200"},
               {"og:image:height", "900"}
             ]

      assert Enum.drop_while(keys, &(&1 != "og:image")) |> Enum.take(3) ==
               ["og:image", "og:image:width", "og:image:height"]
    end

    test "omits og:image size when the :large dimensions are missing" do
      ei = entry_image_with_dimensions([dimension(:medium, 800, 600)])
      result = StructuredData.checkin_og(checkin(%{entry_images: [ei]}))

      assert Enum.any?(result, fn {k, _} -> k == "og:image" end)
      assert og_image_size_tags(result) == []
    end

    test "omits og:image size when dimensions are not loaded" do
      result = StructuredData.checkin_og(checkin(%{entry_images: [entry_image("large.jpg")]}))
      assert og_image_size_tags(result) == []
    end
  end

  # ── post_og/1 ─────────────────────────────────────────────────────────────────

  describe "post_og/1" do
    test "returns og:type article and og:url" do
      p = post(%{id: "ppppppppppp"})
      result = StructuredData.post_og(p)

      assert {"og:type", "article"} in result
      assert Enum.any?(result, fn {k, v} -> k == "og:url" and v =~ "/posts/" end)
    end

    test "includes og:title when name is present" do
      p = post(%{name: "My Great Post"})
      result = StructuredData.post_og(p)
      assert {"og:title", "My Great Post"} in result
    end

    test "omits og:title when name is nil" do
      p = post(%{name: nil})
      result = StructuredData.post_og(p)
      refute Enum.any?(result, fn {k, _} -> k == "og:title" end)
    end

    test "omits og:title when name is empty string" do
      p = post(%{name: ""})
      result = StructuredData.post_og(p)
      refute Enum.any?(result, fn {k, _} -> k == "og:title" end)
    end

    test "includes og:description when summary is present" do
      p = post(%{summary: "A brief summary."})
      result = StructuredData.post_og(p)
      assert {"og:description", "A brief summary."} in result
    end

    test "omits og:description when summary is nil" do
      p = post(%{summary: nil})
      result = StructuredData.post_og(p)
      refute Enum.any?(result, fn {k, _} -> k == "og:description" end)
    end

    test "includes og:image when entry_images is non-empty" do
      ei = entry_image("large.jpg")
      p = post(%{entry_images: [ei]})
      result = StructuredData.post_og(p)
      assert Enum.any?(result, fn {k, _} -> k == "og:image" end)
    end

    test "omits og:image when entry_images is empty" do
      p = post(%{entry_images: []})
      result = StructuredData.post_og(p)
      refute Enum.any?(result, fn {k, _} -> k == "og:image" end)
    end

    test "og:image uses first entry_image (position 0)" do
      ei0 = entry_image("large.jpg")
      ei1 = entry_image("other.jpg")
      p = post(%{entry_images: [ei0, ei1]})
      result = StructuredData.post_og(p)
      {_, url} = Enum.find(result, fn {k, _} -> k == "og:image" end)
      assert is_binary(url)
    end

    test "og:image size comes from the first entry_image" do
      first = entry_image_with_dimensions([dimension(:large, 1200, 800)])
      second = entry_image_with_dimensions([dimension(:large, 640, 480)])
      result = StructuredData.post_og(post(%{entry_images: [first, second]}))

      assert og_image_size_tags(result) == [
               {"og:image:width", "1200"},
               {"og:image:height", "800"}
             ]
    end

    # og:image tests that mutate the global `:waffle, :asset_host` env live in
    # RevixWeb.StructuredDataAssetHostTest below (async: false) so they cannot
    # race with other async tests that read that env (e.g. Revix.Uploaders.Image).
  end

  # ── home_og/2 ─────────────────────────────────────────────────────────────────

  describe "index_description/2" do
    test "names the site in each index page's description" do
      assert StructuredData.index_description(:places, "Trail Log") ==
               "Browse places on Trail Log."

      assert StructuredData.index_description(:checkins, "Trail Log") ==
               "Recent check-ins on Trail Log."

      assert StructuredData.index_description(:posts, "Trail Log") ==
               "Posts from the Trail Log community."
    end
  end

  describe "index page Open Graph tags" do
    defp og(tags, key), do: Enum.find_value(tags, fn {k, v} -> k == key && v end)

    test "use the site's description for each index" do
      for {kind, og_fun} <- [
            places: &StructuredData.places_index_og/1,
            checkins: &StructuredData.checkins_index_og/1,
            posts: &StructuredData.posts_index_og/1
          ] do
        assert og(og_fun.("Trail Log"), "og:description") ==
                 StructuredData.index_description(kind, "Trail Log")
      end
    end
  end

  describe "home_og/2" do
    test "returns og:type website, og:title, og:description, og:url" do
      result = StructuredData.home_og("My Site", "My description")

      assert {"og:type", "website"} in result
      assert {"og:title", "My Site"} in result
      assert {"og:description", "My description"} in result
      assert Enum.any?(result, fn {k, _} -> k == "og:url" end)
    end

    test "omits og:description when description is nil" do
      result = StructuredData.home_og("My Site", nil)
      refute Enum.any?(result, fn {k, _} -> k == "og:description" end)
    end
  end

  # ── home_json_ld/2 ────────────────────────────────────────────────────────────

  describe "home_json_ld/2" do
    test "returns a WebSite schema.org block with name and url" do
      result = StructuredData.home_json_ld("My Site", "My description")

      assert result["@context"] == "https://schema.org"
      assert result["@type"] == "WebSite"
      assert result["name"] == "My Site"
      assert result["description"] == "My description"
      assert is_binary(result["url"])
    end

    test "omits description key when description is nil" do
      result = StructuredData.home_json_ld("My Site", nil)
      refute Map.has_key?(result, "description")
    end
  end
end

defmodule RevixWeb.StructuredDataAssetHostTest do
  # async: false — these tests mutate the global `:waffle, :asset_host` env,
  # which other async tests (e.g. Revix.Uploaders.Image) read.
  use ExUnit.Case, async: false

  alias Revix.Entries.Entry
  alias Revix.Media.EntryImage
  alias Revix.Media.Image
  alias Revix.People.Person
  alias RevixWeb.StructuredData

  setup do
    previous = Application.get_env(:waffle, :asset_host)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:waffle, :asset_host)
      else
        Application.put_env(:waffle, :asset_host, previous)
      end
    end)

    :ok
  end

  test "og:image keeps a protocol-relative asset host URL as-is" do
    Application.put_env(:waffle, :asset_host, "//cdn.example.test")

    {_, url} = og_image(post_with_image())
    assert String.starts_with?(url, "//")
  end

  test "og:image keeps an absolute asset host URL as-is" do
    Application.put_env(:waffle, :asset_host, "https://cdn.example.test")

    {_, url} = og_image(post_with_image())
    assert String.starts_with?(url, "https://")
  end

  defp og_image(p) do
    p |> StructuredData.post_og() |> Enum.find(fn {k, _} -> k == "og:image" end)
  end

  defp post_with_image do
    image = struct(Image, %{id: "iiiiiiiiiii", file: "large.jpg"})
    ei = struct(EntryImage, %{image_id: image.id, image: image, position: 0})

    struct(Entry, %{
      id: "ppppppppppp",
      type: :post,
      uri: "http://example.com/posts/ppppppppppp",
      url: "http://example.com/posts/ppppppppppp",
      author_uri: "http://example.com/people/qqqqqqqqqqq",
      author: struct(Person, %{id: "qqqqqqqqqqq", username: "q", uri: "http://example.com/@q"}),
      published_at_utc: ~U[2026-05-10 14:00:00Z],
      published_at_local: ~N[2026-05-10 10:00:00],
      name: "My Post",
      content: nil,
      summary: nil,
      entry_places: [],
      entry_images: [ei]
    })
  end
end
