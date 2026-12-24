defmodule Revix.ActivityPubTest do
  use ExUnit.Case, async: true

  import Revix.ActivityPub

  @follow %Revix.Follows.Follow{
    id: "FoLLow11111",
    uri: "https://revix.example/follows/FoLLow11111",
    follower_uri: "https://remote.example/users/alice",
    following_uri: "https://revix.example/people/bob"
  }

  @like %Revix.Likes.Like{
    id: "LiKe1111111",
    like_uri: "https://revix.example/likes/LiKe1111111",
    author_uri: "https://revix.example/people/bob",
    object_uri: "https://remote.example/notes/1"
  }

  describe "to_follow_activity/1" do
    test "returns a Follow with the follow's uri as its id" do
      assert to_follow_activity(@follow) == %{
               "type" => "Follow",
               "id" => @follow.uri,
               "actor" => @follow.follower_uri,
               "object" => @follow.following_uri
             }
    end
  end

  describe "to_like_activity/1" do
    test "returns a Like with the like's uri as its id" do
      assert to_like_activity(@like) == %{
               "type" => "Like",
               "id" => @like.like_uri,
               "actor" => @like.author_uri,
               "object" => @like.object_uri
             }
    end
  end

  describe "to_accept_follow_activity/1" do
    test "returns an Accept from the followed person, wrapping the Follow" do
      assert to_accept_follow_activity(@follow) == %{
               "type" => "Accept",
               "id" => Revix.URLs.accept_uri(@follow.id),
               "actor" => @follow.following_uri,
               "object" => to_follow_activity(@follow)
             }
    end
  end

  describe "accept_activity_id/1" do
    test "suffixes the Accept's URL with a fresh 11-character Base58 fragment" do
      url = Revix.URLs.accept_uri("abc")

      assert [^url, suffix] = String.split(accept_activity_id("abc"), "#")
      assert suffix =~ ~r/^[1-9A-HJ-NP-Za-km-z]{11}$/
      assert accept_activity_id("abc") != accept_activity_id("abc")
    end
  end

  describe "to_undo_activity/1" do
    test "wraps the activity, using its actor and its id with #undo appended" do
      like = to_like_activity(@like)

      assert to_undo_activity(like) == %{
               "type" => "Undo",
               "id" => @like.like_uri <> "#undo",
               "actor" => @like.author_uri,
               "object" => like
             }
    end
  end

  describe "update_activity_id/1" do
    test "suffixes the object URI with #update- and an 11-character Base58 id" do
      uri = "https://example.com/people/abc"

      assert "https://example.com/people/abc#update-" <> suffix = update_activity_id(uri)
      assert suffix =~ ~r/\A[1-9A-HJ-NP-Za-km-z]{11}\z/
    end

    test "returns a different id on each call" do
      uri = "https://example.com/people/abc"

      refute update_activity_id(uri) == update_activity_id(uri)
    end
  end

  describe "to_place_activity/1" do
    test "returns a Place object with required fields" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/abc123",
        url: "https://example.com/places/abc123",
        name: "Test Cafe",
        coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326},
        content: nil
      }

      result = to_place_activity(place)

      assert result["type"] == "Place"
      assert result["id"] == place.uri
      assert result["name"] == "Test Cafe"
      assert result["url"] == place.url
    end

    test "includes longitude and latitude from coordinates" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/abc",
        url: "https://example.com/places/abc",
        name: "Mountain View",
        coordinates: %Geo.Point{coordinates: {-122.08, 37.42}, srid: 4326},
        content: nil
      }

      result = to_place_activity(place)

      assert result["longitude"] == -122.08
      assert result["latitude"] == 37.42
    end

    test "omits coordinates when nil" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/abc",
        url: "https://example.com/places/abc",
        name: "No Coords",
        coordinates: nil,
        content: nil
      }

      result = to_place_activity(place)

      refute Map.has_key?(result, "longitude")
      refute Map.has_key?(result, "latitude")
    end

    test "sends the rendered HTML as the summary" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/abc",
        url: "https://example.com/places/abc",
        name: "Described Place",
        coordinates: nil,
        content: "A *great* little cafe.",
        content_html: "<p>A <em>great</em> little cafe.</p>"
      }

      result = to_place_activity(place)

      assert result["summary"] == "<p>A <em>great</em> little cafe.</p>"
    end

    test "escapes content that has no HTML yet" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/abc",
        url: "https://example.com/places/abc",
        name: "Described Place",
        coordinates: nil,
        content: "Fish & <chips>",
        content_html: nil
      }

      assert to_place_activity(place)["summary"] == "Fish &amp; &lt;chips&gt;"
    end

    test "omits summary when content is nil" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/abc",
        url: "https://example.com/places/abc",
        name: "No Description",
        coordinates: nil,
        content: nil
      }

      result = to_place_activity(place)

      refute Map.has_key?(result, "summary")
    end
  end

  describe "activity_audience/1" do
    @public "https://www.w3.org/ns/activitystreams#Public"
    @audience_person %Revix.People.Person{id: "abc12345678"}

    defp entry(visibility), do: %{visibility: visibility, author: @audience_person}

    test "public entries are addressed to Public with followers in cc" do
      followers = Revix.URLs.person_followers_url("abc12345678")
      assert activity_audience(entry(:public)) == {[@public], [followers]}
    end

    test "non-public entries are addressed to followers only, never Public" do
      followers = Revix.URLs.person_followers_url("abc12345678")

      for visibility <- [:followers, :instance, :private] do
        assert activity_audience(entry(visibility)) == {[followers], []}
      end
    end
  end

  describe "to_person_activity/1" do
    @base_person %Revix.People.Person{
      id: "abc12345678",
      uri: "https://example.com/users/abc12345678",
      url: "https://example.com/users/abc12345678",
      username: "alice",
      display_name: "Alice Smith",
      public_key: nil
    }

    test "uses display_name for name when present" do
      result = to_person_activity(@base_person)
      assert result["name"] == "Alice Smith"
    end

    test "falls back to Someone for name when display_name is nil" do
      person = %{@base_person | display_name: nil}
      result = to_person_activity(person)
      assert result["name"] == "Someone"
    end

    test "uses username for preferredUsername when present" do
      result = to_person_activity(@base_person)
      assert result["preferredUsername"] == "alice"
    end

    test "falls back to id for preferredUsername when username is nil" do
      person = %{@base_person | username: nil}
      result = to_person_activity(person)
      assert result["preferredUsername"] == "abc12345678"
    end

    test "includes icon with Image type and png mediaType" do
      result = to_person_activity(@base_person)
      assert %{"type" => "Image", "mediaType" => "image/png", "url" => url} = result["icon"]
      assert String.starts_with?(url, "http")
    end

    test "icon url falls back to identicon when avatar is nil" do
      result = to_person_activity(@base_person)
      assert %{"url" => url} = result["icon"]
      assert String.contains?(url, @base_person.id)
      assert String.starts_with?(url, "http")
    end

    test "federates summary_html as the actor summary" do
      person = %{@base_person | summary_html: "<p>Coffee and <strong>maps</strong>.</p>"}
      result = to_person_activity(person)
      assert result["summary"] == "<p>Coffee and <strong>maps</strong>.</p>"
    end

    test "omits summary when summary_html is nil" do
      result = to_person_activity(@base_person)
      refute Map.has_key?(result, "summary")
    end

    test "omits summary when summary_html is blank" do
      person = %{@base_person | summary_html: ""}
      result = to_person_activity(person)
      refute Map.has_key?(result, "summary")
    end
  end

  describe "to_checkin_activity/1" do
    test "returns a Note object with required fields" do
      checkin = %Revix.Entries.Entry{
        id: "abc12345678",
        uri: "https://example.com/checkins/abc123",
        url: "https://example.com/checkins/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert result["type"] == "Note"
      assert result["id"] == checkin.uri
      assert result["url"] == checkin.url
      assert result["attributedTo"] == checkin.author_uri
      assert result["published"] == "2026-02-19T14:00:00Z"
      assert result["startTime"] == "2026-02-19T12:00:00Z"
      assert result["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
      assert hd(result["cc"]) =~ "/people/authorid/followers"
      assert result["likes"] =~ "/entries/abc12345678/likes"
      assert result["replies"] =~ "/entries/abc12345678/replies"
    end

    test "always includes checkin hashtag in tag" do
      checkin = %Revix.Entries.Entry{
        id: "checkinid123",
        uri: "https://example.com/checkins/abc123",
        url: "https://example.com/checkins/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert result["tag"] == [%{"type" => "Hashtag", "name" => "#checkin"}]
    end

    test "adds the checkin's tags after the checkin hashtag" do
      checkin = %Revix.Entries.Entry{
        id: "checkinid123",
        uri: "https://example.com/checkins/abc123",
        url: "https://example.com/checkins/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        place: nil,
        entry_images: [],
        tags: [
          %Revix.Tags.Tag{name: "Camino de Santiago", uri: "https://example.com/tags/t1"},
          %Revix.Tags.Tag{name: "Café-crawl #2", uri: "https://example.com/tags/t2"},
          %Revix.Tags.Tag{name: "!!!", uri: "https://example.com/tags/t3"}
        ]
      }

      assert to_checkin_activity(checkin)["tag"] == [
               %{"type" => "Hashtag", "name" => "#checkin"},
               %{
                 "type" => "Hashtag",
                 "name" => "#CaminodeSantiago",
                 "href" => "https://example.com/tags/t1"
               },
               %{
                 "type" => "Hashtag",
                 "name" => "#Cafécrawl2",
                 "href" => "https://example.com/tags/t2"
               }
             ]
    end

    test "includes content and mediaType when content_html is present" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: "Great place",
        content_html: "<p>Great place</p>",
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert result["content"] == "<p>Great place</p>"
      assert result["mediaType"] == "text/html"
    end

    test "falls back to raw content when content_html is nil" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: "Just text",
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert result["content"] == "Just text"
      assert result["mediaType"] == "text/html"
    end

    test "always includes content and mediaType even when content is nil" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: nil,
        starts_at_local: nil,
        starts_tz: nil,
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        name: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert is_binary(result["content"])
      assert result["content"] != ""
      assert result["mediaType"] == "text/html"
    end

    test "includes location as plain URI when place_uri is set but place is not loaded" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: "https://example.com/places/pqr",
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert result["location"] == "https://example.com/places/pqr"
    end

    test "includes location as Place object when place is loaded" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/pqr",
        url: "https://example.com/places/pqr",
        name: "Test Cafe",
        coordinates: nil,
        content: nil
      }

      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: "https://example.com/places/pqr",
        place: place,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert result["location"] == %{
               "id" => "https://example.com/places/pqr",
               "type" => "Place",
               "name" => "Test Cafe",
               "url" => "https://example.com/places/pqr"
             }
    end

    test "includes coordinates in location when place has coordinates" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/pqr",
        url: "https://example.com/places/pqr",
        name: "Mountain View",
        coordinates: %Geo.Point{coordinates: {-122.08, 37.42}, srid: 4326},
        content: nil
      }

      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: "https://example.com/places/pqr",
        place: place,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)
      location = result["location"]

      assert location["longitude"] == -122.08
      assert location["latitude"] == 37.42
      assert location["url"] == "https://example.com/places/pqr"
    end

    test "omits location when place_uri is nil" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      refute Map.has_key?(result, "location")
    end

    test "includes context when set" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: "https://example.com/checkins/abc",
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert result["context"] == "https://example.com/checkins/abc"
    end

    test "omits context when nil" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      refute Map.has_key?(result, "context")
    end

    test "handles nil published_at_utc" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: nil,
        starts_at_utc: nil,
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      assert is_nil(result["published"])
      assert is_nil(result["startTime"])
    end

    test "omits attachment key when entry_images is empty" do
      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)

      refute Map.has_key?(result, "attachment")
    end

    test "includes attachment array when entry_images are present" do
      image = %Revix.Media.Image{
        id: 1,
        file: nil,
        content_type: "image/jpeg",
        caption: nil,
        caption_html: nil
      }

      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: [%Revix.Media.EntryImage{position: 0, image: image}]
      }

      result = to_checkin_activity(checkin)

      assert [attachment] = result["attachment"]
      assert attachment["type"] == "Document"
      assert attachment["mediaType"] == "image/jpeg"
      refute Map.has_key?(attachment, "name")
    end

    test "includes markdown-derived name and summary in attachment when caption is set" do
      image = %Revix.Media.Image{
        id: 1,
        file: nil,
        content_type: "image/jpeg",
        caption: "**A lovely** view",
        caption_html: "<p>ignored</p>"
      }

      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: [%Revix.Media.EntryImage{position: 0, image: image}]
      }

      result = to_checkin_activity(checkin)

      assert [attachment] = result["attachment"]
      assert attachment["name"] == "A lovely view"
      assert attachment["summary"] == "A lovely view"
    end

    test "truncates attachment name from caption markdown to 160 chars" do
      repeated = String.duplicate("mountain sunrise panorama ", 15)

      image = %Revix.Media.Image{
        id: 1,
        file: nil,
        content_type: "image/jpeg",
        caption: repeated,
        caption_html: "<p>ignored</p>"
      }

      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: [%Revix.Media.EntryImage{position: 0, image: image}]
      }

      result = to_checkin_activity(checkin)
      [attachment] = result["attachment"]
      name = attachment["name"]

      assert String.length(name) <= 160
      assert String.ends_with?(name, " ...")
    end

    test "truncates attachment summary from caption markdown to 1024 chars" do
      repeated = String.duplicate("mountain sunrise panorama ", 60)

      image = %Revix.Media.Image{
        id: 1,
        file: nil,
        content_type: "image/jpeg",
        caption: repeated,
        caption_html: "<p>ignored</p>"
      }

      checkin = %Revix.Entries.Entry{
        id: "checkinidabc",
        uri: "https://example.com/checkins/abc",
        url: "https://example.com/checkins/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: [%Revix.Media.EntryImage{position: 0, image: image}]
      }

      result = to_checkin_activity(checkin)
      [attachment] = result["attachment"]
      summary = attachment["summary"]

      assert String.length(summary) <= 1024
      assert String.ends_with?(summary, " ...")
    end

    test "omits updated when modified_at_utc is nil" do
      checkin = %Revix.Entries.Entry{
        id: "abc12345678",
        uri: "https://example.com/checkins/abc123",
        url: "https://example.com/checkins/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        modified_at_utc: nil,
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)
      refute Map.has_key?(result, "updated")
    end

    test "includes updated when modified_at_utc is later than published_at_utc" do
      checkin = %Revix.Entries.Entry{
        id: "abc12345678",
        uri: "https://example.com/checkins/abc123",
        url: "https://example.com/checkins/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-02-19 14:00:00Z],
        starts_at_utc: ~U[2026-02-19 12:00:00Z],
        modified_at_utc: ~U[2026-02-20 09:00:00Z],
        content: nil,
        content_html: nil,
        place_uri: nil,
        place: nil,
        context: nil,
        entry_images: []
      }

      result = to_checkin_activity(checkin)
      assert result["updated"] == "2026-02-20T09:00:00Z"
    end
  end

  describe "to_post_activity/1" do
    test "returns a Note object with required fields" do
      post = %Revix.Entries.Entry{
        id: "postidabc123",
        uri: "https://example.com/posts/abc123",
        url: "https://example.com/posts/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: []
      }

      result = to_post_activity(post)

      assert result["type"] == "Note"
      assert result["id"] == post.uri
      assert result["url"] == post.url
      assert result["attributedTo"] == post.author_uri
      assert result["published"] == "2026-05-10T14:00:00Z"
      assert result["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
      assert hd(result["cc"]) =~ "/people/authorid/followers"
      refute Map.has_key?(result, "tag")
      refute Map.has_key?(result, "startTime")
    end

    test "lists the post's tags as hashtags" do
      post = %Revix.Entries.Entry{
        id: "postidabc123",
        uri: "https://example.com/posts/abc123",
        url: "https://example.com/posts/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        entry_images: [],
        entry_places: [],
        tags: [%Revix.Tags.Tag{name: "Essays", uri: "https://example.com/tags/t1"}]
      }

      assert to_post_activity(post)["tag"] == [
               %{
                 "type" => "Hashtag",
                 "name" => "#Essays",
                 "href" => "https://example.com/tags/t1"
               }
             ]
    end

    test "sends a tag's hashtag in its compatibility form" do
      post = %Revix.Entries.Entry{
        id: "postidabc124",
        uri: "https://example.com/posts/abc124",
        url: "https://example.com/posts/abc124",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        entry_images: [],
        entry_places: [],
        tags: [%Revix.Tags.Tag{name: "ＣＯＦＦＥＥ Walks", uri: "https://example.com/tags/t2"}]
      }

      assert [%{"name" => "#COFFEEWalks"}] = to_post_activity(post)["tag"]
    end

    test "includes name when set" do
      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: "Hello World",
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: []
      }

      result = to_post_activity(post)

      assert result["name"] == "Hello World"
    end

    test "omits name when nil" do
      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: []
      }

      result = to_post_activity(post)

      refute Map.has_key?(result, "name")
    end

    test "includes content and mediaType when content_html is present" do
      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: "Hello",
        content_html: "<p>Hello</p>",
        context: nil,
        entry_images: [],
        entry_places: []
      }

      result = to_post_activity(post)

      assert result["content"] == "<p>Hello</p>"
      assert result["mediaType"] == "text/html"
    end

    test "omits attachment key when entry_images is empty" do
      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: []
      }

      result = to_post_activity(post)

      refute Map.has_key?(result, "attachment")
    end

    test "reports image/jpeg for a PNG upload, since :large is always JPEG" do
      image = %Revix.Media.Image{
        id: 1,
        file: "image.jpg",
        content_type: "image/png",
        caption: nil,
        caption_html: nil
      }

      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [%Revix.Media.EntryImage{position: 0, image: image}],
        entry_places: []
      }

      result = to_post_activity(post)

      assert [attachment] = result["attachment"]
      assert attachment["type"] == "Document"
      assert attachment["mediaType"] == "image/jpeg"
    end

    test "omits location and attachment when entry places/images are non-lists" do
      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: nil,
        entry_places: nil
      }

      result = to_post_activity(post)

      refute Map.has_key?(result, "attachment")
      refute Map.has_key?(result, "location")
    end

    test "includes location list with url when entry_places has a loaded place" do
      place = %Revix.Places.Place{
        uri: "https://example.com/places/pqr",
        url: "https://example.com/places/pqr",
        name: "Test Cafe",
        coordinates: nil,
        osm_type: nil,
        osm_id: nil
      }

      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: [
          %Revix.EntryPlaces.EntryPlace{place_uri: "https://example.com/places/pqr", place: place}
        ]
      }

      result = to_post_activity(post)

      assert [location] = result["location"]
      assert location["id"] == "https://example.com/places/pqr"
      assert location["type"] == "Place"
      assert location["name"] == "Test Cafe"
      assert location["url"] == "https://example.com/places/pqr"
    end

    test "includes location with only id and type when place is not loaded" do
      post = %Revix.Entries.Entry{
        id: "postidabcabc",
        uri: "https://example.com/posts/abc",
        url: "https://example.com/posts/abc",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: [
          %Revix.EntryPlaces.EntryPlace{place_uri: "https://example.com/places/pqr", place: nil}
        ]
      }

      result = to_post_activity(post)

      assert [location] = result["location"]
      assert location == %{"id" => "https://example.com/places/pqr", "type" => "Place"}
    end

    test "omits updated when modified_at_utc is nil" do
      post = %Revix.Entries.Entry{
        id: "postidabc123",
        uri: "https://example.com/posts/abc123",
        url: "https://example.com/posts/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        modified_at_utc: nil,
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: []
      }

      result = to_post_activity(post)
      refute Map.has_key?(result, "updated")
    end

    test "includes updated when modified_at_utc is later than published_at_utc" do
      post = %Revix.Entries.Entry{
        id: "postidabc123",
        uri: "https://example.com/posts/abc123",
        url: "https://example.com/posts/abc123",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-10 14:00:00Z],
        modified_at_utc: ~U[2026-05-11 08:00:00Z],
        name: nil,
        content: nil,
        content_html: nil,
        context: nil,
        entry_images: [],
        entry_places: []
      }

      result = to_post_activity(post)
      assert result["updated"] == "2026-05-11T08:00:00Z"
    end
  end

  describe "to_note_activity/1" do
    @base_note %Revix.Entries.Entry{
      id: "noteid12345",
      uri: "https://example.com/notes/noteid12345",
      url: "https://example.com/notes/noteid12345",
      author_uri: "https://example.com/users/xyz",
      author: %Revix.People.Person{id: "authorid"},
      published_at_utc: ~U[2026-05-17 10:00:00Z],
      content: nil,
      content_html: nil,
      in_reply_to_uri: nil,
      context: nil,
      entry_images: []
    }

    test "returns a Note object with required fields including likes and replies" do
      result = to_note_activity(@base_note)

      assert result["type"] == "Note"
      assert result["id"] == @base_note.uri
      assert result["url"] == @base_note.url
      assert result["attributedTo"] == @base_note.author_uri
      assert result["published"] == "2026-05-17T10:00:00Z"
      assert result["to"] == ["https://www.w3.org/ns/activitystreams#Public"]
      assert hd(result["cc"]) =~ "/people/authorid/followers"
      assert result["likes"] =~ "/entries/noteid12345/likes"
      assert result["replies"] =~ "/entries/noteid12345/replies"
    end

    test "omits content and mediaType for an image-only note" do
      image = %Revix.Media.Image{id: 1, file: "image.jpg", content_type: "image/jpeg"}

      note = %{
        @base_note
        | starts_at_utc: ~U[2026-05-17 10:00:00Z],
          entry_images: [%Revix.Media.EntryImage{position: 0, image: image}]
      }

      result = to_note_activity(note)

      assert [_attachment] = result["attachment"]
      refute Map.has_key?(result, "content")
      refute Map.has_key?(result, "mediaType")
    end

    test "omits content and mediaType when content is only whitespace" do
      result = to_note_activity(%{@base_note | content: "  \n "})

      refute Map.has_key?(result, "content")
      refute Map.has_key?(result, "mediaType")
    end

    test "uses content_html as HTML content when present" do
      note = %{@base_note | content: "Nice *spot*", content_html: "<p>Nice <em>spot</em></p>"}
      result = to_note_activity(note)

      assert result["content"] == "<p>Nice <em>spot</em></p>"
      assert result["mediaType"] == "text/html"
    end

    test "falls back to raw content when content_html is nil" do
      result = to_note_activity(%{@base_note | content: "Nice spot"})

      assert result["content"] == "Nice spot"
      assert result["mediaType"] == "text/html"
    end

    test "omits inReplyTo when in_reply_to_uri is nil" do
      result = to_note_activity(@base_note)
      refute Map.has_key?(result, "inReplyTo")
    end

    test "includes inReplyTo when in_reply_to_uri is set" do
      note = %{@base_note | in_reply_to_uri: "https://example.com/checkins/parent"}
      result = to_note_activity(note)
      assert result["inReplyTo"] == "https://example.com/checkins/parent"
    end

    test "omits updated when modified_at_utc is nil" do
      result = to_note_activity(@base_note)
      refute Map.has_key?(result, "updated")
    end

    test "includes updated when modified_at_utc is later than published_at_utc" do
      note = %{@base_note | modified_at_utc: ~U[2026-05-18 09:00:00Z]}
      result = to_note_activity(note)
      assert result["updated"] == "2026-05-18T09:00:00Z"
    end

    test "omits updated when modified_at_utc equals published_at_utc" do
      note = %{@base_note | modified_at_utc: ~U[2026-05-17 10:00:00Z]}
      result = to_note_activity(note)
      refute Map.has_key?(result, "updated")
    end

    test "has no tag and only the followers cc without a remote parent" do
      result = to_note_activity(@base_note, nil)

      refute Map.has_key?(result, "tag")
      assert [followers] = result["cc"]
      assert followers =~ "/people/authorid/followers"
    end
  end

  describe "to_note_activity/2 with a remote parent" do
    @parent_author_uri "https://remote.example.com/users/bob"

    defp remote_parent(author) do
      %Revix.Entries.Entry{
        uri: "https://remote.example.com/notes/1",
        origin: :remote,
        author_uri: @parent_author_uri,
        author: author
      }
    end

    test "cc's and mentions the parent's author by handle" do
      parent = remote_parent(%Revix.People.Person{uri: @parent_author_uri, username: "bob"})
      note = %{@base_note | in_reply_to_uri: parent.uri}

      result = to_note_activity(note, parent)

      assert [followers, @parent_author_uri] = result["cc"]
      assert followers =~ "/people/authorid/followers"

      assert result["tag"] == [
               %{
                 "type" => "Mention",
                 "href" => @parent_author_uri,
                 "name" => "@bob@remote.example.com"
               }
             ]
    end

    test "names the mention by URI when the author's username isn't known" do
      result = to_note_activity(@base_note, remote_parent(nil))

      assert [%{"type" => "Mention", "href" => @parent_author_uri, "name" => @parent_author_uri}] =
               result["tag"]

      assert List.last(result["cc"]) == @parent_author_uri
    end

    test "names the mention by URI when the author's URI has no host" do
      parent = %{
        remote_parent(%Revix.People.Person{uri: "tag:remote,2026:bob", username: "bob"})
        | author_uri: "tag:remote,2026:bob"
      }

      assert [%{"name" => "tag:remote,2026:bob", "href" => "tag:remote,2026:bob"}] =
               to_note_activity(@base_note, parent)["tag"]
    end

    test "names the mention by URI when the author's URI has an empty host" do
      uri = "https:///users/bob"
      parent = %{remote_parent(%Revix.People.Person{uri: uri, username: "bob"}) | author_uri: uri}

      assert [%{"name" => ^uri}] = to_note_activity(@base_note, parent)["tag"]
    end

    test "names the mention by URI when the author's username is blank" do
      parent = remote_parent(%Revix.People.Person{uri: @parent_author_uri, username: ""})

      assert [%{"name" => @parent_author_uri}] = to_note_activity(@base_note, parent)["tag"]
    end

    test "names the mention by URI when the author has no username" do
      parent = remote_parent(%Revix.People.Person{uri: @parent_author_uri, username: nil})

      assert [%{"name" => @parent_author_uri}] = to_note_activity(@base_note, parent)["tag"]
    end
  end

  describe "inline photos" do
    @inline_image %Revix.Media.Image{
      id: "Ab3dEf5GhJk",
      file: %{file_name: "test.jpg", updated_at: ~U[2026-01-01 00:00:00Z]},
      content_type: "image/jpeg",
      alt: "Sunset"
    }

    defp with_inline_photo(entry) do
      %{
        entry
        | content: "Hi\n\n![x](attachment:Ab3dEf5GhJk)",
          content_html: ~s(<p>Hi</p><img src="attachment:Ab3dEf5GhJk" />),
          entry_images: [%Revix.Media.EntryImage{position: 0, image: @inline_image}]
      }
    end

    test "a checkin's content shows the photo in place and still lists it as an attachment" do
      checkin =
        with_inline_photo(%Revix.Entries.Entry{
          id: "checkinidabc",
          uri: "https://example.com/checkins/abc",
          url: "https://example.com/checkins/abc",
          author_uri: "https://example.com/users/xyz",
          author: %Revix.People.Person{id: "authorid"},
          published_at_utc: ~U[2026-02-19 14:00:00Z],
          starts_at_utc: ~U[2026-02-19 12:00:00Z],
          place_uri: nil,
          place: nil,
          context: nil
        })

      result = to_checkin_activity(checkin)

      assert result["content"] ==
               "<p>Hi</p>" <> Revix.Entries.InlineImages.figure_html(@inline_image)

      assert [%{"url" => url}] = result["attachment"]
      assert url == Revix.Uploaders.Image.public_url(@inline_image, :large)
    end

    test "a note's content shows the photo in place" do
      result =
        to_note_activity(
          with_inline_photo(%Revix.Entries.Entry{
            id: "noteid12345",
            uri: "https://example.com/notes/noteid12345",
            url: "https://example.com/notes/noteid12345",
            author_uri: "https://example.com/users/xyz",
            author: %Revix.People.Person{id: "authorid"},
            published_at_utc: ~U[2026-05-17 10:00:00Z],
            in_reply_to_uri: nil,
            context: nil
          })
        )

      assert result["content"] ==
               "<p>Hi</p>" <> Revix.Entries.InlineImages.figure_html(@inline_image)
    end

    test "drops markers when the entry's images aren't loaded" do
      note = %Revix.Entries.Entry{
        id: "noteid12345",
        uri: "https://example.com/notes/noteid12345",
        url: "https://example.com/notes/noteid12345",
        author_uri: "https://example.com/users/xyz",
        author: %Revix.People.Person{id: "authorid"},
        published_at_utc: ~U[2026-05-17 10:00:00Z],
        content: "Hi",
        content_html: ~s(<p>Hi</p><img src="attachment:Ab3dEf5GhJk" />)
      }

      assert to_note_activity(note)["content"] == "<p>Hi</p>"
    end
  end

  describe "to_tombstone_activity/1" do
    @tombstoned_entry %Revix.Entries.Entry{
      id: "noteid12345",
      uri: "https://example.com/notes/noteid12345",
      tombstoned_at: ~U[2026-08-01 12:00:00Z]
    }

    test "returns a Tombstone object with id, formerType, and deleted" do
      result = to_tombstone_activity(@tombstoned_entry)

      assert result["type"] == "Tombstone"
      assert result["id"] == @tombstoned_entry.uri
      assert result["formerType"] == "Note"
      assert result["deleted"] == "2026-08-01T12:00:00Z"

      assert result["@context"] == [
               "https://www.w3.org/ns/activitystreams",
               %{"schema" => "https://schema.org/", "sameAs" => "schema:sameAs"}
             ]
    end

    test "omits deleted when tombstoned_at is nil" do
      entry = %{@tombstoned_entry | tombstoned_at: nil}
      result = to_tombstone_activity(entry)
      refute result["deleted"]
    end
  end
end

defmodule Revix.ActivityPubAssetHostTest do
  # async: false — this test mutates the global `:waffle, :asset_host` env,
  # which other async tests (e.g. Revix.Uploaders.Image) read.
  use ExUnit.Case, async: false

  import Revix.ActivityPub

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

  test "to_post_activity/1 keeps protocol-relative attachment URLs as-is" do
    Application.put_env(:waffle, :asset_host, "//cdn.example.test")

    image = %Revix.Media.Image{
      id: 1,
      file: "image.jpg",
      content_type: "image/png",
      caption: nil,
      caption_html: nil
    }

    post = %Revix.Entries.Entry{
      id: "postidabcabc",
      uri: "https://example.com/posts/abc",
      url: "https://example.com/posts/abc",
      author_uri: "https://example.com/users/xyz",
      author: %Revix.People.Person{id: "authorid"},
      published_at_utc: ~U[2026-05-10 14:00:00Z],
      name: nil,
      content: nil,
      content_html: nil,
      context: nil,
      entry_images: [%Revix.Media.EntryImage{position: 0, image: image}],
      entry_places: []
    }

    [attachment] = to_post_activity(post)["attachment"]

    assert String.starts_with?(attachment["url"], "//")
  end
end
