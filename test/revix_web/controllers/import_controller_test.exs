defmodule RevixWeb.ImportControllerTest do
  # Grouped: both import modules lock the same fixed ids.
  use RevixWeb.ConnCase, async: true, group: :imports

  import Revix.ApiTokensFixtures
  import Revix.EntriesFixtures
  import Revix.MediaFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.Entries.Entry
  alias Revix.Media
  alias Revix.Media.Image
  alias Revix.People.Person
  alias Revix.People.Scope
  alias Revix.Places.Place
  alias Revix.Repo
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.ImportController

  @place %{
    "name" => "Blue Bird Café",
    "latitude" => 39.75,
    "longitude" => -104.99,
    "content" => "Good coffee"
  }

  setup %{conn: conn} do
    scope = owner_scope_fixture()
    {_token, plain} = api_token_fixture(scope)

    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> plain)
      |> put_req_header("accept", "application/json")

    %{conn: conn, scope: scope}
  end

  defp upload(path, name, type),
    do: %Plug.Upload{path: path, filename: name, content_type: type}

  test "refuses a request without a token", %{conn: conn} do
    conn =
      conn |> delete_req_header("authorization") |> put("/api/import/places/PLACE111111", @place)

    assert %{"error" => "invalid_token"} = json_response(conn, 401)
    refute Repo.get(Place, "PLACE111111")
  end

  test "rejects unauthenticated requests before reading the body", %{conn: conn} do
    conn =
      conn
      |> delete_req_header("authorization")
      |> put_req_header("content-type", "application/json")
      |> put("/api/import/places/PLACE111111", "{")

    assert %{"error" => "invalid_token"} = json_response(conn, 401)
  end

  describe "PUT /api/import/places/:id" do
    test "creates the place at its canonical address", %{conn: conn} do
      body = Map.merge(@place, %{"uri" => "https://evil.example/p", "origin" => "remote"})

      conn = put(conn, "/api/import/places/PLACE111111", body)

      place = Repo.get!(Place, "PLACE111111")

      assert json_response(conn, 201) == %{
               "status" => "created",
               "id" => "PLACE111111",
               "uri" => CanonicalRoutes.place_uri("PLACE111111"),
               "url" => CanonicalRoutes.place_url("PLACE111111", "blue-bird-cafe")
             }

      assert place.uri == CanonicalRoutes.place_uri("PLACE111111")
      assert place.origin == :local
    end

    test "skips a place it already has, and overwrites it when asked", %{conn: conn} do
      put(conn, "/api/import/places/PLACE111111", @place)
      renamed = %{@place | "name" => "Renamed"}

      skipped = put(conn, "/api/import/places/PLACE111111", renamed)
      assert %{"status" => "skipped", "id" => "PLACE111111"} = json_response(skipped, 200)
      assert Repo.get!(Place, "PLACE111111").name == "Blue Bird Café"

      overwritten = put(conn, "/api/import/places/PLACE111111?overwrite=true", renamed)
      assert %{"status" => "overwritten"} = json_response(overwritten, 200)
      assert Repo.get!(Place, "PLACE111111").name == "Renamed"
    end

    test "only overwrites when asked with true", %{conn: conn} do
      put(conn, "/api/import/places/PLACE111111", @place)

      conn = put(conn, "/api/import/places/PLACE111111?overwrite=yes", %{@place | "name" => "X"})

      assert %{"status" => "skipped"} = json_response(conn, 200)
    end

    test "refuses an id held by a remote place", %{conn: conn} do
      place_fixture(%{id: "PLACE111111", origin: :remote, uri: "https://remote.example/p/1"})

      conn = put(conn, "/api/import/places/PLACE111111", @place)

      assert json_response(conn, 409) == %{"error" => "conflict"}
    end

    test "refuses a malformed id", %{conn: conn} do
      conn = put(conn, "/api/import/places/not-base58", @place)

      assert json_response(conn, 422) == %{"error" => "invalid_id"}
    end

    test "reports what's wrong with the fields", %{conn: conn} do
      conn = put(conn, "/api/import/places/PLACE111111", Map.delete(@place, "name"))

      assert %{"error" => "invalid", "errors" => %{"name" => ["can't be blank"]}} =
               json_response(conn, 422)
    end

    test "fills in the details of an error message", %{conn: conn} do
      conn = put(conn, "/api/import/places/PLACE111111", %{@place | "latitude" => 91})

      assert %{"errors" => %{"latitude" => ["must be less than or equal to 90"]}} =
               json_response(conn, 422)
    end
  end

  describe "PUT /api/import/images/:id" do
    test "stores an uploaded photo as the token's owner", %{conn: conn, scope: scope} do
      conn =
        put(conn, "/api/import/images/PHoTo111111", %{
          "file" => upload("test/support/fixtures/test.jpg", "a.jpg", "image/jpeg"),
          "alt" => "A cup",
          "caption" => "Morning",
          "author_uri" => "https://evil.example/u"
        })

      assert json_response(conn, 201) == %{"status" => "created", "id" => "PHoTo111111"}

      image = Repo.get!(Image, "PHoTo111111")
      assert image.alt == "A cup"
      assert image.caption == "Morning"
      assert image.original_filename == "a.jpg"
      assert image.author_uri == scope.person.uri
    end

    test "won't take a file named by a string", %{conn: conn} do
      conn =
        put(conn, "/api/import/images/PHoTo111111", %{"file" => "test/support/fixtures/test.jpg"})

      assert %{"error" => "invalid", "errors" => %{"file" => _}} = json_response(conn, 422)
      refute Repo.get(Image, "PHoTo111111")
    end

    test "won't take a file described by a map", %{conn: conn} do
      file = %{"filename" => "a.jpg", "path" => "test/support/fixtures/test.jpg"}

      conn = put(conn, "/api/import/images/PHoTo111111", %{"file" => file})

      assert %{"error" => "invalid", "errors" => %{"file" => _}} = json_response(conn, 422)
      refute Repo.get(Image, "PHoTo111111")
    end

    @tag :capture_log
    test "refuses a file that isn't an image", %{conn: conn} do
      conn =
        put(conn, "/api/import/images/PHoTo111111", %{
          "file" => upload("mix.exs", "notes.jpg", "image/jpeg")
        })

      assert %{"error" => "invalid"} = json_response(conn, 422)
      refute Repo.get(Image, "PHoTo111111")
    end
  end

  describe "PUT /api/import/people/:id" do
    test "creates a confirmed person at their canonical address", %{conn: conn} do
      conn =
        put(conn, "/api/import/people/PERSoN11111", %{
          "email" => "ada@example.com",
          "display_name" => "Ada",
          "avatar" => upload("test/support/fixtures/test.png", "face.png", "image/png"),
          "role" => "owner",
          "origin" => "remote"
        })

      assert json_response(conn, 201) == %{
               "status" => "created",
               "id" => "PERSoN11111",
               "uri" => CanonicalRoutes.person_uri("PERSoN11111"),
               "url" => CanonicalRoutes.person_url("PERSoN11111", nil)
             }

      person = Repo.get!(Person, "PERSoN11111")
      assert person.role == :user
      assert person.origin == :local
      assert person.display_name == "Ada"
      assert person.notification_schedule == :none
      assert %DateTime{} = person.confirmed_at
      assert %{file_name: "face.png"} = person.avatar
    end

    test "takes a digest schedule", %{conn: conn} do
      body = %{"email" => "ada@example.com", "notification_schedule" => "weekly"}

      conn = put(conn, "/api/import/people/PERSoN11111", body)

      assert json_response(conn, 201)["status"] == "created"
      assert Repo.get!(Person, "PERSoN11111").notification_schedule == :weekly
    end

    test "returns the person who already has the email, never changing them", %{conn: conn} do
      existing = person_fixture(%{email: "ada@example.com"})
      body = %{"email" => "ada@example.com", "display_name" => "Ada"}

      conn = put(conn, "/api/import/people/PERSoN11111?overwrite=true", body)

      assert %{"status" => "skipped", "id" => id} = json_response(conn, 200)
      assert id == existing.id
      assert Repo.get!(Person, existing.id).display_name == nil
    end

    test "won't take an avatar named by a string", %{conn: conn} do
      body = %{"email" => "ada@example.com", "avatar" => "test/support/fixtures/test.png"}

      conn = put(conn, "/api/import/people/PERSoN11111", body)

      assert json_response(conn, 422) == %{
               "error" => "invalid",
               "errors" => %{"avatar" => ["must be an uploaded file"]}
             }

      refute Repo.get(Person, "PERSoN11111")
    end

    test "reports what's wrong with the fields", %{conn: conn} do
      conn = put(conn, "/api/import/people/PERSoN11111", %{"email" => "nope"})

      assert %{"errors" => %{"email" => [_]}} = json_response(conn, 422)
    end
  end

  describe "PUT /api/import/entries/:id" do
    setup %{scope: scope} do
      place =
        place_fixture(%{
          id: "PLACE111111",
          uri: CanonicalRoutes.place_uri("PLACE111111"),
          slug: "blue-bird"
        })

      image_fixture(%{id: "PHoTo111111", author_uri: scope.person.uri})
      %{place: place}
    end

    @checkin %{
      "type" => "checkin",
      "content" => "Espresso",
      "published_at_utc" => "2024-03-10T18:30:00Z",
      "published_tz" => "America/Denver",
      "starts_at_utc" => "2024-03-10T18:15:00Z",
      "starts_tz" => "America/Denver",
      "place_id" => "PLACE111111",
      "image_ids" => ["PHoTo111111"]
    }

    @post %{
      "type" => "post",
      "name" => "A walk",
      "content" => "Long walk",
      "published_at_utc" => "2023-07-01T02:00:00Z",
      "published_tz" => "America/Los_Angeles",
      "place_ids" => ["PLACE111111"],
      "image_ids" => ["PHoTo111111"]
    }

    test "creates a checkin at its canonical address", %{conn: conn, place: place} do
      conn = put(conn, "/api/import/entries/CHECK111111", Map.put(@checkin, "origin", "remote"))

      assert json_response(conn, 201) == %{
               "status" => "created",
               "id" => "CHECK111111",
               "uri" => CanonicalRoutes.checkin_uri("CHECK111111"),
               "url" => CanonicalRoutes.checkin_url("CHECK111111", "blue-bird")
             }

      entry = Repo.get!(Entry, "CHECK111111")
      assert entry.origin == :local
      assert entry.place_uri == place.uri
      assert entry.published_at_utc == ~U[2024-03-10 18:30:00Z]
      assert Enum.map(Media.get_images_for_entry(entry.id), & &1.id) == ["PHoTo111111"]
    end

    test "uses the full location when building an imported checkin URL", %{
      conn: conn,
      place: place
    } do
      place =
        place
        |> Ecto.Changeset.change(country: "us", secondary: "colorado", city: "denver")
        |> Repo.update!()

      expected = CanonicalRoutes.checkin_url(%{id: "CHECK111111", place: place})
      assert expected =~ "/us/colorado/denver/blue-bird"

      assert %{"url" => ^expected} =
               conn |> put("/api/import/entries/CHECK111111", @checkin) |> json_response(201)

      assert Repo.get!(Entry, "CHECK111111").url == expected
    end

    test "rebuilds checkin URLs when an imported place is renamed", %{conn: conn} do
      conn |> put("/api/import/entries/CHECK111111", @checkin) |> json_response(201)
      before = Repo.get!(Entry, "CHECK111111")

      conn
      |> put("/api/import/places/PLACE111111?overwrite=true", %{@place | "name" => "Renamed"})
      |> json_response(200)

      updated = Entry |> Repo.get!(before.id) |> Repo.preload(:place)
      assert updated.url == CanonicalRoutes.checkin_url(updated)
      assert updated.url =~ "/renamed"
      assert updated.uri == before.uri
      assert updated.place_uri == before.place_uri
    end

    test "creates a post at its dated address", %{conn: conn} do
      conn = put(conn, "/api/import/entries/PoST1111111", @post)

      entry = Repo.get!(Entry, "PoST1111111")

      assert json_response(conn, 201) == %{
               "status" => "created",
               "id" => "PoST1111111",
               "uri" => CanonicalRoutes.post_uri("PoST1111111"),
               "url" => CanonicalRoutes.post_url(entry)
             }

      assert entry.url =~ "/posts/PoST1111111/2023/06/30/a-walk"
    end

    test "a published import is visible in the public Atom and RSS feeds", %{conn: conn} do
      payload = %{@post | "name" => "Imported feed entry"}

      assert %{"uri" => uri} =
               conn |> put("/api/import/entries/PoST1111111", payload) |> json_response(201)

      for path <- ["/feed.atom", "/feed.rss"] do
        body = build_conn() |> get(path) |> response(200)
        assert body =~ "Imported feed entry"
        assert body =~ uri
      end
    end

    test "skips an entry it already has, and overwrites it when asked", %{conn: conn} do
      put(conn, "/api/import/entries/CHECK111111", @checkin)
      changed = %{@checkin | "content" => "Cortado"}

      assert %{"status" => "skipped"} =
               conn |> put("/api/import/entries/CHECK111111", changed) |> json_response(200)

      assert %{"status" => "overwritten"} =
               conn
               |> put("/api/import/entries/CHECK111111?overwrite=true", changed)
               |> json_response(200)

      assert Repo.get!(Entry, "CHECK111111").content == "Cortado"
    end

    test "bounds the number of references before resolving them", %{conn: conn} do
      for field <- ["image_ids", "place_ids"] do
        params = Map.put(@post, field, List.duplicate("PLACE999999", 65))

        assert %{"errors" => %{^field => ["must contain at most 64 IDs"]}} =
                 conn |> put("/api/import/entries/PoST1111111", params) |> json_response(422)
      end

      refute Repo.get(Entry, "PoST1111111")
    end

    test "rejects malformed reference lists without detaching anything", %{conn: conn} do
      path = "/api/import/entries/PoST1111111"
      conn |> put(path, @post) |> json_response(201)

      for {field, value} <- [{"image_ids", false}, {"place_ids", "PLACE111111"}] do
        assert %{"errors" => %{^field => ["must be an array of IDs"]}} =
                 conn
                 |> put(path <> "?overwrite=true", Map.put(@post, field, value))
                 |> json_response(422)
      end

      entry = Repo.get!(Entry, "PoST1111111")
      assert [_] = Media.get_images_for_entry(entry.id)
      assert [_] = Revix.EntryPlaces.get_places_for_entry(entry.uri)
    end

    test "names a reference it can't find", %{conn: conn} do
      conn =
        put(conn, "/api/import/entries/CHECK111111", %{@checkin | "place_id" => "NoPE1111111"})

      assert json_response(conn, 404) == %{
               "error" => "missing",
               "kind" => "place",
               "id" => "NoPE1111111"
             }
    end

    test "tags the entry with the owner's tags", %{conn: conn} do
      params = Map.put(@post, "tags", ["Hiking", "Desert"])

      conn |> put("/api/import/entries/PoST1111111", params) |> json_response(201)

      entry = Repo.get!(Entry, "PoST1111111")
      tags = Revix.Tags.list_tags_for_entry(entry)
      assert Enum.map(tags, & &1.name) == ["Desert", "Hiking"]
      assert Enum.all?(tags, &(&1.uri == CanonicalRoutes.tag_uri(&1.id)))
    end

    test "refuses tags that aren't a list of names", %{conn: conn} do
      for tags <- ["Hiking", [""], [1]] do
        assert json_response(
                 put(conn, "/api/import/entries/PoST1111111", Map.put(@post, "tags", tags)),
                 422
               ) ==
                 %{"error" => "invalid", "errors" => %{"tags" => ["must be an array of names"]}}
      end
    end

    test "refuses more than 64 tags", %{conn: conn} do
      params = Map.put(@post, "tags", Enum.map(1..65, &"Tag #{&1}"))

      assert json_response(put(conn, "/api/import/entries/PoST1111111", params), 422) ==
               %{"error" => "invalid", "errors" => %{"tags" => ["must contain at most 64 names"]}}
    end

    test "names a tag it can't use", %{conn: conn} do
      params = Map.put(@post, "tags", ["Hiking", "???"])

      assert json_response(put(conn, "/api/import/entries/PoST1111111", params), 422) ==
               %{
                 "error" => "invalid",
                 "errors" => %{
                   "tags" => [
                     ~s("???" must be at most 100 characters, with a letter or digit and no control characters)
                   ]
                 }
               }
    end

    test "refuses an unknown type", %{conn: conn} do
      conn = put(conn, "/api/import/entries/CHECK111111", %{@checkin | "type" => "event"})

      assert json_response(conn, 422) == %{"error" => "invalid_type"}
    end

    test "creates a note under a post at its canonical address", %{conn: conn} do
      put(conn, "/api/import/entries/PoST1111111", Map.drop(@post, ["place_ids", "image_ids"]))
      author = person_fixture()

      conn =
        put(conn, "/api/import/entries/NoTE1111111", %{
          "type" => "note",
          "content" => "Lovely",
          "published_at_utc" => "2023-07-02T15:00:00Z",
          "published_tz" => "America/Los_Angeles",
          "author_id" => author.id,
          "in_reply_to_id" => "PoST1111111"
        })

      assert json_response(conn, 201) == %{
               "status" => "created",
               "id" => "NoTE1111111",
               "uri" => CanonicalRoutes.note_uri("NoTE1111111"),
               "url" => CanonicalRoutes.note_url("NoTE1111111")
             }

      note = Repo.get!(Entry, "NoTE1111111")
      assert note.author_uri == author.uri
      assert note.in_reply_to_uri == Repo.get!(Entry, "PoST1111111").uri
    end

    test "names a note's missing author or parent", %{conn: conn} do
      body = %{
        "type" => "note",
        "content" => "Lovely",
        "published_at_utc" => "2023-07-02T15:00:00Z",
        "published_tz" => "UTC",
        "author_id" => "PERSoN99999",
        "in_reply_to_id" => "PoST9999999"
      }

      conn = put(conn, "/api/import/entries/NoTE1111111", body)

      assert json_response(conn, 404) == %{
               "error" => "missing",
               "kind" => "person",
               "id" => "PERSoN99999"
             }
    end

    test "refuses tags on a note", %{conn: conn} do
      body = %{"type" => "note", "tags" => ["Hiking"]}

      conn = put(conn, "/api/import/entries/NoTE1111111", body)

      assert json_response(conn, 422) == %{
               "error" => "invalid",
               "errors" => %{"tags" => ["are not taken by notes"]}
             }
    end

    test "refuses an id held by someone else's entry", %{conn: conn} do
      checkin_fixture(%{id: "CHECK111111"})

      conn = put(conn, "/api/import/entries/CHECK111111", @checkin)

      assert json_response(conn, 409) == %{"error" => "conflict"}
    end

    test "reports what's wrong with the fields", %{conn: conn} do
      conn = put(conn, "/api/import/entries/CHECK111111", %{@checkin | "published_tz" => "Nope"})

      assert %{"errors" => %{"published_tz" => ["is not a valid timezone"]}} =
               json_response(conn, 422)
    end
  end

  test "refuses a scope that isn't the owner's" do
    scope = Scope.for_person(person_fixture())

    conn =
      build_conn()
      |> assign(:current_scope, scope)
      |> ImportController.place(Map.put(@place, "id", "PLACE111111"))

    assert json_response(conn, 403) == %{"error" => "forbidden"}
  end
end
