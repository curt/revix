defmodule Revix.ImportsTest do
  # Grouped: both import modules lock the same fixed ids.
  use Revix.DataCase, async: true, group: :imports

  import Ecto.Query
  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.MediaFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.EntryPlaces
  alias Revix.Imports
  alias Revix.Media
  alias Revix.Media.Image
  alias Revix.Media.ImageDimension
  alias Revix.Notifications.Notification
  alias Revix.People
  alias Revix.People.Person
  alias Revix.People.Scope
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Tags
  alias Revix.Tags.Tag

  @base "https://revix.test"

  defp owner_scope do
    person = person_fixture()
    {:ok, _} = People.set_person_role(person, :owner)
    Scope.for_person(People.get_person!(person.id))
  end

  defp place_opts(extra \\ []) do
    Keyword.merge(
      [
        uri_fn: fn id -> "#{@base}/places/#{id}" end,
        url_fn: fn %{id: id, slug: slug} -> "#{@base}/places/#{id}/#{slug}" end,
        checkin_uri_fn: fn %{id: id} -> "#{@base}/checkins/#{id}" end,
        checkin_url_fn: fn %{id: id, place: %{slug: slug}} ->
          "#{@base}/checkins/#{id}/#{slug}"
        end
      ],
      extra
    )
  end

  @place %{
    "name" => "Blue Bird Café",
    "latitude" => 39.75,
    "longitude" => -104.99,
    "altitude" => 1609.0,
    "content" => "Good coffee"
  }

  setup do
    %{scope: owner_scope()}
  end

  describe "put_place/4" do
    test "creates a local place with the given id", %{scope: scope} do
      assert {:ok, :created, %Place{} = place} =
               Imports.put_place(scope, "PLACE111111", @place, place_opts())

      stored = Repo.get!(Place, "PLACE111111")
      assert place.id == "PLACE111111"
      assert stored.origin == :local
      assert stored.name == "Blue Bird Café"
      assert stored.uri == "#{@base}/places/PLACE111111"
      assert stored.url == "#{@base}/places/PLACE111111/blue-bird-cafe"
      assert stored.coordinates == %Geo.Point{coordinates: {-104.99, 39.75}, srid: 4326}
      assert stored.altitude == 1609.0
      assert stored.content_html =~ "Good coffee"
    end

    test "leaves an existing place alone by default", %{scope: scope} do
      {:ok, :created, _} = Imports.put_place(scope, "PLACE111111", @place, place_opts())

      assert {:ok, :skipped, %Place{name: "Blue Bird Café"}} =
               Imports.put_place(
                 scope,
                 "PLACE111111",
                 %{@place | "name" => "Renamed"},
                 place_opts()
               )

      assert Repo.get!(Place, "PLACE111111").name == "Blue Bird Café"
    end

    test "replaces an existing place when asked, keeping its URI", %{scope: scope} do
      {:ok, :created, _} = Imports.put_place(scope, "PLACE111111", @place, place_opts())
      attrs = %{@place | "name" => "Renamed", "latitude" => 40.0}

      assert {:ok, :overwritten, %Place{name: "Renamed"}} =
               Imports.put_place(scope, "PLACE111111", attrs, place_opts(overwrite: true))

      stored = Repo.get!(Place, "PLACE111111")
      assert stored.name == "Renamed"
      assert stored.uri == "#{@base}/places/PLACE111111"
      assert stored.url == "#{@base}/places/PLACE111111/renamed"
      assert stored.coordinates == %Geo.Point{coordinates: {-104.99, 40.0}, srid: 4326}
    end

    test "refuses an id taken by a remote place", %{scope: scope} do
      place_fixture(%{id: "PLACE111111", origin: :remote, uri: "https://remote.example/p/1"})

      assert {:error, :conflict} =
               Imports.put_place(scope, "PLACE111111", @place, place_opts(overwrite: true))

      assert Repo.get!(Place, "PLACE111111").origin == :remote
    end

    test "refuses a malformed id", %{scope: scope} do
      for id <- ["short", "PLACE1111110", "PLACE11111O", "jpXCZedGfVR", nil] do
        assert {:error, :invalid_id} = Imports.put_place(scope, id, @place, place_opts())
      end
    end

    test "returns the changeset for invalid attributes", %{scope: scope} do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Imports.put_place(scope, "PLACE111111", %{@place | "name" => ""}, place_opts())

      assert %{name: ["can't be blank"]} = errors_on(changeset)
      refute Repo.get(Place, "PLACE111111")
    end

    test "is refused for anyone but the owner" do
      assert {:error, :forbidden} =
               Imports.put_place(person_scope_fixture(), "PLACE111111", @place, place_opts())

      refute Repo.get(Place, "PLACE111111")
    end
  end

  defp upload(path \\ "test/support/fixtures/test.jpg", name \\ "raw.jpg", type \\ "image/jpeg"),
    do: %Plug.Upload{path: path, filename: name, content_type: type}

  describe "put_image/4" do
    test "creates an image with the given id, by the owner", %{scope: scope} do
      attrs = %{"file" => upload(), "alt" => "A cup", "caption" => "Morning *cup*"}

      assert {:ok, :created, %Image{id: "PHoTo111111"}} =
               Imports.put_image(scope, "PHoTo111111", attrs, [])

      stored = Repo.get!(Image, "PHoTo111111")
      assert stored.author_uri == scope.person.uri
      assert stored.alt == "A cup"
      assert stored.caption_html =~ "<em>cup</em>"
      assert stored.content_type == "image/jpeg"
      assert stored.original_filename == "raw.jpg"

      assert Repo.aggregate(from(d in ImageDimension, where: d.image_id == "PHoTo111111"), :count) ==
               2
    end

    test "leaves an existing image alone by default", %{scope: scope} do
      {:ok, :created, _} = Imports.put_image(scope, "PHoTo111111", %{"file" => upload()}, [])

      attrs = %{"file" => upload("test/support/fixtures/test.png", "b.png", "image/png")}

      assert {:ok, :skipped, %Image{original_filename: "raw.jpg"}} =
               Imports.put_image(scope, "PHoTo111111", attrs, [])
    end

    test "replaces an existing image's file and details when asked", %{scope: scope} do
      {:ok, :created, _} =
        Imports.put_image(scope, "PHoTo111111", %{"file" => upload(), "alt" => "Old"}, [])

      attrs = %{
        "file" => upload("test/support/fixtures/test.png", "b.png", "image/png"),
        "alt" => "New"
      }

      assert {:ok, :overwritten, %Image{}} =
               Imports.put_image(scope, "PHoTo111111", attrs, overwrite: true)

      stored = Repo.get!(Image, "PHoTo111111")
      assert stored.alt == "New"
      assert stored.content_type == "image/png"
      assert stored.original_filename == "b.png"
      assert stored.author_uri == scope.person.uri
    end

    test "a delayed cleanup cannot delete a recreated imported image", %{scope: scope} do
      attrs = %{"file" => upload()}
      {:ok, :created, previous} = Imports.put_image(scope, "PHoTo111111", attrs, [])
      Repo.delete!(previous)
      {:ok, :created, current} = Imports.put_image(scope, previous.id, attrs, [])

      :ok = Revix.Uploaders.Image.delete({previous.file, previous})

      prefix = Application.fetch_env!(:waffle, :storage_dir_prefix)
      current_path = Revix.Uploaders.Image.storage_path(current)
      assert File.regular?(Path.join([prefix, current_path, "original.jpg"]))
    end

    test "refuses an id taken by someone else's image", %{scope: scope} do
      image_fixture(%{id: "PHoTo111111", author_uri: "https://remote.example/u/x"})

      assert {:error, :conflict} =
               Imports.put_image(scope, "PHoTo111111", %{"file" => upload()}, overwrite: true)
    end

    test "returns the changeset for a file that isn't an image", %{scope: scope} do
      attrs = %{"file" => upload("mix.exs", "notes.jpg", "image/jpeg")}

      assert {:error, %Ecto.Changeset{}} = Imports.put_image(scope, "PHoTo111111", attrs, [])
      refute Repo.get(Image, "PHoTo111111")
    end

    test "returns the changeset when the file is missing", %{scope: scope} do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Imports.put_image(scope, "PHoTo111111", %{"alt" => "x"}, [])

      assert %{file: ["can't be blank"]} = errors_on(changeset)
    end

    test "won't replace an image without a new file", %{scope: scope} do
      {:ok, :created, _} = Imports.put_image(scope, "PHoTo111111", %{"file" => upload()}, [])

      assert {:error, %Ecto.Changeset{} = changeset} =
               Imports.put_image(scope, "PHoTo111111", %{"alt" => "x"}, overwrite: true)

      assert %{file: ["can't be blank"]} = errors_on(changeset)
      assert Repo.get!(Image, "PHoTo111111").original_filename == "raw.jpg"
    end

    test "only takes the alt text, caption, and file from the caller", %{scope: scope} do
      attrs = %{
        "file" => upload(),
        "author_uri" => "https://evil.example/u",
        "content_type" => "x"
      }

      {:ok, :created, _} = Imports.put_image(scope, "PHoTo111111", attrs, [])

      stored = Repo.get!(Image, "PHoTo111111")
      assert stored.author_uri == scope.person.uri
      assert stored.content_type == "image/jpeg"
    end

    test "refuses a malformed id", %{scope: scope} do
      for id <- ["IMAGE111111", "jpXCZedGfVR"] do
        assert {:error, :invalid_id} = Imports.put_image(scope, id, %{}, [])
      end
    end

    test "is refused for anyone but the owner" do
      assert {:error, :forbidden} =
               Imports.put_image(person_scope_fixture(), "PHoTo111111", %{"file" => upload()}, [])
    end
  end

  defp person_opts(extra \\ []) do
    Keyword.merge(
      [
        uri_fn: fn id -> "#{@base}/people/#{id}" end,
        url_fn: fn id, nil -> "#{@base}/@#{id}" end
      ],
      extra
    )
  end

  defp person_attrs(extra \\ %{}),
    do: Map.merge(%{"email" => "ada@example.com", "display_name" => "Ada"}, extra)

  defp remote_person(email_owner_uri) do
    %Person{}
    |> Person.remote_changeset(%{id: "REMoTE11111", uri: email_owner_uri})
    |> Repo.insert!()
  end

  describe "put_person/4" do
    test "creates a confirmed local person who gets no digests, with keys", %{scope: scope} do
      assert {:ok, :created, %Person{id: "PERSoN11111"}} =
               Imports.put_person(scope, "PERSoN11111", person_attrs(), person_opts())

      person = Repo.get!(Person, "PERSoN11111")
      assert person.origin == :local
      assert person.email == "ada@example.com"
      assert person.display_name == "Ada"
      assert person.uri == "#{@base}/people/PERSoN11111"
      assert person.url == "#{@base}/@PERSoN11111"
      assert person.role == :user
      assert person.notification_schedule == :none
      assert %DateTime{} = person.confirmed_at
      assert person.public_key =~ "BEGIN PUBLIC KEY"
      assert person.private_key =~ "BEGIN RSA PRIVATE KEY"
      assert person.avatar == nil
    end

    test "keeps the digest schedule it is given", %{scope: scope} do
      for {schedule, n} <- Enum.with_index(~w(hourly daily weekly monthly none)) do
        id = "PERSoN1111#{n + 1}"

        attrs =
          person_attrs(%{"email" => "p#{n}@example.com", "notification_schedule" => schedule})

        assert {:ok, :created, _} = Imports.put_person(scope, id, attrs, person_opts())
        assert Repo.get!(Person, id).notification_schedule == String.to_existing_atom(schedule)
      end
    end

    test "refuses a schedule it doesn't know, or none at all", %{scope: scope} do
      for schedule <- ["yearly", nil] do
        attrs = person_attrs(%{"notification_schedule" => schedule})

        assert {:error, changeset} =
                 Imports.put_person(scope, "PERSoN11111", attrs, person_opts())

        assert %{notification_schedule: [_]} = errors_on(changeset)
      end

      refute Repo.get(Person, "PERSoN11111")
    end

    test "leaves the schedule of someone it already has", %{scope: scope} do
      existing = person_fixture(%{email: "ada@example.com"})
      attrs = person_attrs(%{"notification_schedule" => "weekly"})

      assert {:ok, :skipped, _} = Imports.put_person(scope, "PERSoN11111", attrs, person_opts())
      assert Repo.get!(Person, existing.id).notification_schedule == :daily
    end

    test "stores the avatar it is given", %{scope: scope} do
      attrs = person_attrs(%{"avatar" => upload()})

      assert {:ok, :created, person} =
               Imports.put_person(scope, "PERSoN11111", attrs, person_opts())

      assert %{file_name: "raw.jpg"} = person.avatar
      assert %{file_name: "raw.jpg"} = Repo.get!(Person, "PERSoN11111").avatar
    end

    @tag :capture_log
    test "creates nobody for an avatar that isn't an image", %{scope: scope} do
      attrs = person_attrs(%{"avatar" => upload("mix.exs", "face.jpg", "image/jpeg")})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Imports.put_person(scope, "PERSoN11111", attrs, person_opts())

      assert %{avatar: [_]} = errors_on(changeset)
      refute Repo.get(Person, "PERSoN11111")
    end

    test "refuses an avatar that isn't an uploaded file", %{scope: scope} do
      attrs = person_attrs(%{"avatar" => "test/support/fixtures/test.jpg"})

      assert {:error, :invalid_avatar} =
               Imports.put_person(scope, "PERSoN11111", attrs, person_opts())

      refute Repo.get(Person, "PERSoN11111")
    end

    test "returns a local person who has the email, unchanged", %{scope: scope} do
      existing = person_fixture(%{email: "ada@example.com"})
      attrs = person_attrs(%{"email" => "ADA@example.com", "display_name" => "Other"})

      assert {:ok, :skipped, %Person{id: id}} =
               Imports.put_person(scope, "PERSoN11111", attrs, person_opts(overwrite: true))

      assert id == existing.id
      assert Repo.get!(Person, existing.id).display_name == nil
      refute Repo.get(Person, "PERSoN11111")
    end

    test "refuses an email of a remote person", %{scope: scope} do
      remote = remote_person("https://remote.example/users/ada")

      assert {:error, :conflict} =
               Imports.put_person(
                 scope,
                 "PERSoN11111",
                 person_attrs(%{"email" => remote.email}),
                 person_opts()
               )
    end

    test "returns the local person with the id, who has since changed their email", %{
      scope: scope
    } do
      {:ok, :created, _} =
        Imports.put_person(scope, "PERSoN11111", person_attrs(), person_opts())

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Person, "PERSoN11111"), email: "a@new.example")
      )

      assert {:ok, :skipped, %Person{id: "PERSoN11111", email: "a@new.example"}} =
               Imports.put_person(scope, "PERSoN11111", person_attrs(), person_opts())

      refute People.get_person_by_email("ada@example.com")
    end

    test "refuses an id taken by a remote person with another email", %{scope: scope} do
      remote_person("https://remote.example/users/ada")

      assert {:error, :conflict} =
               Imports.put_person(scope, "REMoTE11111", person_attrs(), person_opts())

      refute People.get_person_by_email("ada@example.com")
    end

    test "returns the changeset for invalid attributes", %{scope: scope} do
      long = String.duplicate("a", Person.display_name_max_length() + 1)

      for attrs <- [
            person_attrs(%{"email" => "not an email"}),
            person_attrs(%{"email" => nil}),
            person_attrs(%{"display_name" => long})
          ] do
        assert {:error, %Ecto.Changeset{}} =
                 Imports.put_person(scope, "PERSoN11111", attrs, person_opts())
      end

      refute Repo.get(Person, "PERSoN11111")
    end

    test "sends no email", %{scope: scope} do
      drain_mailbox()
      {:ok, :created, _} = Imports.put_person(scope, "PERSoN11111", person_attrs(), person_opts())
      refute_received {:email, _}
      assert all_enqueued() == []
    end

    test "refuses a malformed id", %{scope: scope} do
      for id <- ["short", "jpXCZedGfVR"] do
        assert {:error, :invalid_id} =
                 Imports.put_person(scope, id, person_attrs(), person_opts())
      end
    end

    test "is refused for anyone but the owner" do
      assert {:error, :forbidden} =
               Imports.put_person(
                 person_scope_fixture(),
                 "PERSoN11111",
                 person_attrs(),
                 person_opts()
               )
    end
  end

  defp entry_opts(extra \\ []) do
    Keyword.merge(
      [
        uri_fn: fn
          :checkin, id -> "#{@base}/checkins/#{id}"
          :post, id -> "#{@base}/posts/#{id}"
          :note, id -> "#{@base}/notes/#{id}"
        end,
        url_fn: fn
          %{type: :note, id: id} ->
            "#{@base}/notes/#{id}"

          %{type: :checkin, id: id, place: %{slug: slug}} ->
            "#{@base}/checkins/#{id}/#{slug}"

          %{type: :post, id: id, published_at_local: local} ->
            "#{@base}/posts/#{id}/#{local.year}"
        end,
        tag_uri_fn: fn id -> "#{@base}/tags/#{id}" end
      ],
      extra
    )
  end

  # Fixtures send account emails; clear them so only the import's messages count.
  defp drain_mailbox do
    receive do
      _ -> drain_mailbox()
    after
      0 -> :ok
    end
  end

  defp local_place(id), do: place_fixture(%{id: id, uri: "#{@base}/places/#{id}"})

  defp owned_image(scope, id), do: image_fixture(%{id: id, author_uri: scope.person.uri})

  defp image_ids(entry), do: Enum.map(Media.get_images_for_entry(entry.id), & &1.id)

  defp place_uris(entry),
    do: Enum.map(EntryPlaces.get_places_for_entry(entry.uri), & &1.place_uri)

  defp checkin_attrs(extra \\ %{}) do
    Map.merge(
      %{
        "type" => "checkin",
        "content" => "Espresso",
        "published_at_utc" => "2024-03-10T18:30:00Z",
        "published_tz" => "America/Denver",
        "starts_at_utc" => "2024-03-10T18:15:00Z",
        "starts_tz" => "America/Denver",
        "place_id" => "PLACE111111",
        "image_ids" => ["PHoTo111111", "PHoTo222222"]
      },
      extra
    )
  end

  defp post_attrs(extra \\ %{}) do
    Map.merge(
      %{
        "type" => "post",
        "name" => "A walk",
        "content" => "Long walk",
        "published_at_utc" => "2023-07-01T02:00:00Z",
        "published_tz" => "America/Los_Angeles",
        "place_ids" => ["PLACE111111", "PLACE222222"],
        "image_ids" => ["PHoTo111111"]
      },
      extra
    )
  end

  describe "put_entry/4 for a checkin" do
    setup %{scope: scope} do
      %{
        place:
          place_fixture(%{id: "PLACE111111", uri: "#{@base}/places/PLACE111111", slug: "here"}),
        images: [owned_image(scope, "PHoTo111111"), owned_image(scope, "PHoTo222222")]
      }
    end

    test "creates the checkin with its original times, place, and photos in order", %{
      scope: scope
    } do
      assert {:ok, :created, %Entry{id: "CHECK111111"}} =
               Imports.put_entry(scope, "CHECK111111", checkin_attrs(), entry_opts())

      entry = Repo.get!(Entry, "CHECK111111")
      assert entry.type == :checkin
      assert entry.origin == :local
      assert entry.author_uri == scope.person.uri
      assert entry.uri == "#{@base}/checkins/CHECK111111"
      assert entry.url == "#{@base}/checkins/CHECK111111/here"
      assert entry.place_uri == "#{@base}/places/PLACE111111"
      assert entry.published_at_utc == ~U[2024-03-10 18:30:00Z]
      assert entry.starts_at_local == ~N[2024-03-10 12:15:00]
      assert entry.content_html =~ "Espresso"
      assert "tag:" <> _ = entry.context
      assert image_ids(entry) == ["PHoTo111111", "PHoTo222222"]
    end

    test "broadcasts, delivers, and notifies nothing", %{scope: scope} do
      Entries.subscribe_to_feed()
      drain_mailbox()

      {:ok, :created, _} = Imports.put_entry(scope, "CHECK111111", checkin_attrs(), entry_opts())

      # The feed topic is shared with other async tests, so only this entry's events count.
      refute_receive {_event, %Entry{id: "CHECK111111"}}, 50
      refute_received {:email, _}
      assert all_enqueued() == []
    end

    test "leaves an existing checkin alone by default", %{scope: scope} do
      {:ok, :created, _} = Imports.put_entry(scope, "CHECK111111", checkin_attrs(), entry_opts())

      assert {:ok, :skipped, %Entry{content: "Espresso"}} =
               Imports.put_entry(
                 scope,
                 "CHECK111111",
                 checkin_attrs(%{"content" => "Changed", "image_ids" => []}),
                 entry_opts()
               )

      entry = Repo.get!(Entry, "CHECK111111")
      assert entry.content == "Espresso"
      assert image_ids(entry) == ["PHoTo111111", "PHoTo222222"]
    end

    test "skips an existing entry even when a reference is missing", %{scope: scope} do
      {:ok, :created, entry} =
        Imports.put_entry(scope, "CHECK111111", checkin_attrs(), entry_opts())

      attrs = checkin_attrs(%{"image_ids" => ["PHoTo999999"]})

      assert {:ok, :skipped, ^entry} =
               Imports.put_entry(scope, "CHECK111111", attrs, entry_opts())
    end

    test "rejects overwriting a tombstoned entry", %{scope: scope} do
      {:ok, :created, entry} =
        Imports.put_entry(scope, "CHECK111111", checkin_attrs(), entry_opts())

      {:ok, tombstone} = entry |> Entry.tombstone_changeset() |> Repo.update()
      attrs = checkin_attrs(%{"content" => "Replacement"})

      assert {:error, :conflict} =
               Imports.put_entry(scope, entry.id, attrs, entry_opts(overwrite: true))

      assert Repo.get!(Entry, entry.id) == tombstone
    end

    test "replaces the checkin and its photos when asked, keeping its URI and conversation",
         %{scope: scope} do
      {:ok, :created, created} =
        Imports.put_entry(scope, "CHECK111111", checkin_attrs(), entry_opts())

      local_place("PLACE222222")
      owned_image(scope, "PHoTo333333")

      attrs =
        checkin_attrs(%{
          "content" => "Cortado",
          "starts_at_utc" => "2024-03-10T19:00:00Z",
          "place_id" => "PLACE222222",
          "image_ids" => ["PHoTo333333", "PHoTo111111"]
        })

      assert {:ok, :overwritten, _} =
               Imports.put_entry(scope, "CHECK111111", attrs, entry_opts(overwrite: true))

      entry = Repo.get!(Entry, "CHECK111111")
      assert entry.content == "Cortado"
      assert entry.starts_at_local == ~N[2024-03-10 13:00:00]
      assert entry.place_uri == "#{@base}/places/PLACE222222"
      assert entry.uri == created.uri
      assert entry.context == created.context
      assert image_ids(entry) == ["PHoTo333333", "PHoTo111111"]
      assert {:error, :not_found} = Media.get_image("PHoTo222222")
      assert Repo.get!(Place, "PLACE111111")
    end

    test "keeps a dropped photo that another entry still shows", %{scope: scope} do
      other = checkin_fixture(%{author_uri: scope.person.uri})
      {:ok, _} = Media.attach_image_to_entry(other.id, "PHoTo222222", 0)
      {:ok, :created, _} = Imports.put_entry(scope, "CHECK111111", checkin_attrs(), entry_opts())

      {:ok, :overwritten, _} =
        Imports.put_entry(
          scope,
          "CHECK111111",
          checkin_attrs(%{"image_ids" => ["PHoTo111111"]}),
          entry_opts(overwrite: true)
        )

      assert {:ok, _} = Media.get_image("PHoTo222222")
    end

    test "names a place that doesn't exist or isn't local", %{scope: scope} do
      place_fixture(%{id: "PLACE333333", origin: :remote, uri: "https://remote.example/p/3"})

      for place_id <- ["PLACE999999", "PLACE333333", nil, "bad"] do
        assert {:error, {:missing, :place, ^place_id}} =
                 Imports.put_entry(
                   scope,
                   "CHECK111111",
                   checkin_attrs(%{"place_id" => place_id}),
                   entry_opts()
                 )
      end

      refute Repo.get(Entry, "CHECK111111")
    end

    test "names a photo that doesn't exist or isn't the owner's", %{scope: scope} do
      image_fixture(%{id: "PHoTo444444", author_uri: "https://remote.example/u/x"})

      for image_id <- ["PHoTo999999", "PHoTo444444"] do
        assert {:error, {:missing, :image, ^image_id}} =
                 Imports.put_entry(
                   scope,
                   "CHECK111111",
                   checkin_attrs(%{"image_ids" => ["PHoTo111111", image_id]}),
                   entry_opts()
                 )
      end

      refute Repo.get(Entry, "CHECK111111")
    end

    test "attaches a photo listed twice only once", %{scope: scope} do
      attrs = checkin_attrs(%{"image_ids" => ["PHoTo111111", "PHoTo111111", "PHoTo222222"]})

      {:ok, :created, entry} = Imports.put_entry(scope, "CHECK111111", attrs, entry_opts())

      assert image_ids(entry) == ["PHoTo111111", "PHoTo222222"]
    end

    test "returns the changeset for invalid attributes and writes nothing", %{scope: scope} do
      attrs = checkin_attrs(%{"starts_tz" => "Nope"})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Imports.put_entry(scope, "CHECK111111", attrs, entry_opts())

      assert %{starts_tz: ["is not a valid timezone"]} = errors_on(changeset)
      refute Repo.get(Entry, "CHECK111111")
      assert Repo.aggregate(Revix.Media.EntryImage, :count) == 0
    end

    test "refuses an id taken by a remote entry, someone else's, or another type", %{
      scope: scope
    } do
      checkin_fixture(%{id: "REMoTE11111", origin: :remote, author_uri: scope.person.uri})
      checkin_fixture(%{id: "THEiR111111"})
      post_fixture(%{id: "PoST1111111", author_uri: scope.person.uri})

      for id <- ["REMoTE11111", "THEiR111111", "PoST1111111"] do
        assert {:error, :conflict} =
                 Imports.put_entry(scope, id, checkin_attrs(), entry_opts(overwrite: true))
      end
    end

    test "refuses an unknown type", %{scope: scope} do
      assert {:error, :invalid_type} =
               Imports.put_entry(
                 scope,
                 "CHECK111111",
                 checkin_attrs(%{"type" => "event"}),
                 entry_opts()
               )
    end

    test "refuses a malformed id", %{scope: scope} do
      for id <- ["nope", "jpXCZedGfVR"] do
        assert {:error, :invalid_id} =
                 Imports.put_entry(scope, id, checkin_attrs(), entry_opts())
      end
    end

    test "is refused for anyone but the owner" do
      assert {:error, :forbidden} =
               Imports.put_entry(
                 person_scope_fixture(),
                 "CHECK111111",
                 checkin_attrs(),
                 entry_opts()
               )
    end
  end

  describe "put_entry/4 for a post" do
    setup %{scope: scope} do
      local_place("PLACE111111")
      local_place("PLACE222222")
      owned_image(scope, "PHoTo111111")
      :ok
    end

    test "creates the post with its places in order and no checkin place", %{scope: scope} do
      assert {:ok, :created, _} =
               Imports.put_entry(scope, "PoST1111111", post_attrs(), entry_opts())

      entry = Repo.get!(Entry, "PoST1111111")
      assert entry.type == :post
      assert entry.name == "A walk"
      assert entry.place_uri == nil
      assert entry.published_at_local == ~N[2023-06-30 19:00:00]
      assert entry.url == "#{@base}/posts/PoST1111111/2023"
      assert place_uris(entry) == ["#{@base}/places/PLACE111111", "#{@base}/places/PLACE222222"]
      assert image_ids(entry) == ["PHoTo111111"]
    end

    test "needs neither places nor photos", %{scope: scope} do
      attrs = post_attrs() |> Map.drop(["place_ids", "image_ids"])

      assert {:ok, :created, entry} = Imports.put_entry(scope, "PoST1111111", attrs, entry_opts())
      assert place_uris(entry) == []
      assert image_ids(entry) == []
    end

    test "replaces its places when asked", %{scope: scope} do
      {:ok, :created, _} = Imports.put_entry(scope, "PoST1111111", post_attrs(), entry_opts())
      local_place("PLACE333333")

      {:ok, :overwritten, entry} =
        Imports.put_entry(
          scope,
          "PoST1111111",
          post_attrs(%{"place_ids" => ["PLACE222222", "PLACE333333"], "image_ids" => []}),
          entry_opts(overwrite: true)
        )

      assert Enum.sort(place_uris(entry)) ==
               ["#{@base}/places/PLACE222222", "#{@base}/places/PLACE333333"]

      assert image_ids(entry) == []
    end

    test "names a place that doesn't exist", %{scope: scope} do
      attrs = post_attrs(%{"place_ids" => ["PLACE111111", "PLACE999999"]})

      assert {:error, {:missing, :place, "PLACE999999"}} =
               Imports.put_entry(scope, "PoST1111111", attrs, entry_opts())

      refute Repo.get(Entry, "PoST1111111")
    end

    test "broadcasts, delivers, and notifies nothing", %{scope: scope} do
      Entries.subscribe_to_feed()
      drain_mailbox()

      {:ok, :created, _} = Imports.put_entry(scope, "PoST1111111", post_attrs(), entry_opts())

      refute_receive {_event, %Entry{id: "PoST1111111"}}, 50
      refute_received {:email, _}
      assert all_enqueued() == []
    end
  end

  describe "put_entry/4 with tags" do
    defp tag_names(entry), do: entry |> Tags.list_tags_for_entry() |> Enum.map(& &1.name)

    # Transaction-level advisory locks last until the test's sandbox transaction ends.
    defp advisory_locks do
      Repo.one(
        from l in fragment("pg_locks"),
          where: l.locktype == "advisory" and l.pid == fragment("pg_backend_pid()"),
          select: count()
      )
    end

    defp put_post(scope, tags, extra_opts \\ []) do
      attrs = post_attrs(%{"place_ids" => [], "image_ids" => [], "tags" => tags})
      Imports.put_entry(scope, "PoST1111111", attrs, entry_opts(extra_opts))
    end

    test "creates the owner's tags and tags the entry", %{scope: scope} do
      assert {:ok, :created, entry} = put_post(scope, ["Hiking", "Cave Creek"])

      assert tag_names(entry) == ["Cave Creek", "Hiking"]

      tag = Repo.get_by!(Tag, name: "Hiking")
      assert tag.author_uri == scope.person.uri
      assert tag.origin == :local
      assert tag.uri == "#{@base}/tags/#{tag.id}"
    end

    test "reuses the owner's tag with the same hashtag or slug", %{scope: scope} do
      existing = tag_fixture(%{name: "Hiking", author_uri: scope.person.uri})

      assert {:ok, :created, entry} = put_post(scope, ["hiking", " HIKING "])

      assert [%Tag{id: id}] = Tags.list_tags_for_entry(entry)
      assert id == existing.id
      assert Repo.aggregate(Tag, :count) == 1
    end

    test "replaces the tags when overwriting", %{scope: scope} do
      {:ok, :created, _} = put_post(scope, ["Hiking", "Desert"])

      assert {:ok, :overwritten, entry} = put_post(scope, ["Desert", "Rain"], overwrite: true)

      assert tag_names(entry) == ["Desert", "Rain"]
    end

    test "leaves the tags alone when none are given", %{scope: scope} do
      {:ok, :created, _} = put_post(scope, ["Hiking"])
      attrs = post_attrs(%{"place_ids" => [], "image_ids" => []})

      assert {:ok, :overwritten, entry} =
               Imports.put_entry(scope, "PoST1111111", attrs, entry_opts(overwrite: true))

      assert tag_names(entry) == ["Hiking"]
    end

    test "clears the tags when given an empty list", %{scope: scope} do
      {:ok, :created, _} = put_post(scope, ["Hiking"])

      assert {:ok, :overwritten, entry} = put_post(scope, [], overwrite: true)

      assert tag_names(entry) == []
    end

    test "doesn't touch the tags of a skipped entry", %{scope: scope} do
      {:ok, :created, _} = put_post(scope, ["Hiking"])

      assert {:ok, :skipped, entry} = put_post(scope, ["Rain"])

      assert tag_names(entry) == ["Hiking"]
      refute Repo.get_by(Tag, name: "Rain")
    end

    test "tags a checkin too", %{scope: scope} do
      local_place("PLACE111111")
      attrs = checkin_attrs(%{"image_ids" => [], "tags" => ["Coffee"]})

      assert {:ok, :created, entry} =
               Imports.put_entry(scope, "CHECK111111", attrs, entry_opts())

      assert tag_names(entry) == ["Coffee"]
    end

    test "refuses tags that aren't a list of names", %{scope: scope} do
      for tags <- ["Hiking", [1], [""], ["  "], [nil]] do
        assert {:error, :invalid_tags} = put_post(scope, tags)
      end

      refute Repo.get(Entry, "PoST1111111")
    end

    test "refuses more than 64 tags", %{scope: scope} do
      tags = Enum.map(1..65, &"Tag #{&1}")

      assert {:error, {:too_many_tags, 64}} = put_post(scope, tags)
      assert {:ok, :created, _} = put_post(scope, Enum.take(tags, 64))
    end

    test "counts names that share a slug once toward the limit", %{scope: scope} do
      tags = Enum.map(1..64, &"Tag #{&1}") ++ ["tag 1", " TAG 2 "]

      assert {:ok, :created, entry} = put_post(scope, tags)
      assert length(Tags.list_tags_for_entry(entry)) == 64
    end

    # "€" and "EU" share the slug "eu"; only "EU" has a hashtag.
    test "counts names that share only a slug once toward the limit", %{scope: scope} do
      tags = Enum.map(1..63, &"Tag #{&1}") ++ ["€", "EU"]

      assert {:ok, :created, entry} = put_post(scope, tags)
      assert length(Tags.list_tags_for_entry(entry)) == 64
    end

    test "counts names that share a hashtag once toward the limit", %{scope: scope} do
      tags = Enum.map(1..63, &"Tag #{&1}") ++ ["Cave Creek", "CaveCreek"]

      assert {:ok, :created, entry} = put_post(scope, tags)
      assert length(Tags.list_tags_for_entry(entry)) == 64
    end

    # "€" has slug "eu" and no hashtag; "E-U" has slug "e-u" and hashtag "eu".
    test "keeps a name without a hashtag apart from one whose hashtag is its slug", %{
      scope: scope
    } do
      assert {:ok, :created, entry} = put_post(scope, ["€", "E-U"])
      assert length(Tags.list_tags_for_entry(entry)) == 2
    end

    test "refuses a tag name with a control character", %{scope: scope} do
      assert {:error, {:invalid_tag, "Hi\u0000king"}} = put_post(scope, ["Hi\u0000king"])
      assert {:error, {:invalid_tag, "Hi\nking"}} = put_post(scope, ["Hi\nking"])
      refute Repo.get(Entry, "PoST1111111")
    end

    test "refuses a tag name too long or with nothing to slug, writing nothing", %{
      scope: scope
    } do
      long = String.duplicate("a", Tag.name_max() + 1)

      assert {:error, {:invalid_tag, ^long}} = put_post(scope, ["Hiking", long])
      assert {:error, {:invalid_tag, "???"}} = put_post(scope, ["Hiking", " ??? "])

      refute Repo.get(Entry, "PoST1111111")
      refute Repo.get_by(Tag, name: "Hiking")
    end

    test "takes a name of exactly the longest length", %{scope: scope} do
      longest = String.duplicate("a", Tag.name_max())

      assert {:ok, :created, _entry} = put_post(scope, [" #{longest} "])
      assert Repo.get_by(Tag, name: longest)
    end

    test "measures a tag name in characters, not bytes", %{scope: scope} do
      longest = String.duplicate("é", Tag.name_max())

      assert {:ok, :created, _entry} = put_post(scope, [longest])
      assert Repo.get_by(Tag, name: longest)
    end

    # Concurrent imports would otherwise both create a new tag, and one entry would fail.
    test "holds the owner's tag lock while tagging", %{scope: scope} do
      {:ok, :created, _entry} = put_post(scope, ["Hiking"])
      assert advisory_locks() == 1
    end

    test "takes no tag lock when tags are left alone", %{scope: scope} do
      attrs = post_attrs(%{"place_ids" => [], "image_ids" => []})
      {:ok, :created, _entry} = Imports.put_entry(scope, "PoST1111111", attrs, entry_opts())
      assert advisory_locks() == 0
    end

    test "broadcasts, delivers, and notifies nothing", %{scope: scope} do
      Entries.subscribe_to_feed()
      {:ok, :created, _} = put_post(scope, ["Hiking"])
      drain_mailbox()

      assert {:ok, :overwritten, _} = put_post(scope, ["Rain"], overwrite: true)

      refute_receive {_event, %Entry{id: "PoST1111111"}}, 50
      refute_received {:email, _}
      assert all_enqueued() == []
    end
  end

  defp note_attrs(author, parent_id, extra \\ %{}) do
    Map.merge(
      %{
        "type" => "note",
        "content" => "Lovely *walk*",
        "published_at_utc" => "2023-07-02T15:00:00Z",
        "published_tz" => "America/Los_Angeles",
        "author_id" => author.id,
        "in_reply_to_id" => parent_id
      },
      extra
    )
  end

  describe "put_entry/4 for a note" do
    setup %{scope: scope} do
      attrs = post_attrs(%{"place_ids" => [], "image_ids" => []})
      {:ok, :created, post} = Imports.put_entry(scope, "PoST1111111", attrs, entry_opts())
      %{post: post, author: person_fixture()}
    end

    test "creates a reply to a post by the given author, in the post's thread", %{
      scope: scope,
      post: post,
      author: author
    } do
      assert {:ok, :created, %Entry{id: "NoTE1111111"}} =
               Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      note = Repo.get!(Entry, "NoTE1111111")
      assert note.type == :note
      assert note.origin == :local
      assert note.author_uri == author.uri
      assert note.in_reply_to_uri == post.uri
      assert note.context == post.context
      assert note.visibility == :public
      assert note.uri == "#{@base}/notes/NoTE1111111"
      assert note.url == "#{@base}/notes/NoTE1111111"
      assert note.published_at_utc == ~U[2023-07-02 15:00:00Z]
      assert note.published_at_local == ~N[2023-07-02 08:00:00]
      assert note.published_tz == "America/Los_Angeles"
      assert note.content == "Lovely *walk*"
      assert note.content_html =~ "<em>walk</em>"
    end

    test "nests a reply to a note in the same thread", %{scope: scope, post: post, author: author} do
      {:ok, :created, parent} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      assert {:ok, :created, reply} =
               Imports.put_entry(
                 scope,
                 "NoTE2222222",
                 note_attrs(scope.person, parent.id),
                 entry_opts()
               )

      assert reply.in_reply_to_uri == parent.uri
      assert reply.context == post.context
      assert reply.author_uri == scope.person.uri
    end

    test "takes a checkin's thread, which is the checkin's", %{scope: scope, author: author} do
      checkin = checkin_fixture()
      comment = comment_fixture(scope, checkin)

      {:ok, :created, note} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, comment.id), entry_opts())

      assert note.in_reply_to_uri == comment.uri
      assert note.context == comment.context
    end

    test "follows the visibility of what it replies to", %{scope: scope, author: author} do
      post = post_fixture(%{visibility: :followers})

      {:ok, :created, note} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      assert note.visibility == :followers
    end

    test "names an author who isn't a local person", %{scope: scope, post: post} do
      remote = remote_person("https://remote.example/users/ada")

      for author_id <- [remote.id, "PERSoN99999", "bad", nil] do
        attrs = note_attrs(%{id: author_id}, post.id)

        assert {:error, {:missing, :person, ^author_id}} =
                 Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts())
      end

      refute Repo.get(Entry, "NoTE1111111")
    end

    test "names a parent that isn't a local, live entry", %{scope: scope, author: author} do
      tombstoned = post_fixture(%{tombstoned_at: DateTime.utc_now(:second)})
      remote = post_fixture(%{origin: :remote, uri: "https://remote.example/posts/1"})

      for parent_id <- [tombstoned.id, remote.id, "PoST9999999", "bad", nil] do
        assert {:error, {:missing, :entry, ^parent_id}} =
                 Imports.put_entry(
                   scope,
                   "NoTE1111111",
                   note_attrs(author, parent_id),
                   entry_opts()
                 )
      end
    end

    test "takes no tags, places, or photos", %{scope: scope, post: post, author: author} do
      for {field, value} <- [{"tags", ["Hiking"]}, {"place_ids", []}, {"image_ids", []}] do
        attrs = note_attrs(author, post.id, %{field => value})

        assert {:error, {:not_for_notes, ^field}} =
                 Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts())
      end
    end

    test "returns the changeset for invalid attributes", %{
      scope: scope,
      post: post,
      author: author
    } do
      for field <- ~w(content published_at_utc published_tz) do
        attrs = note_attrs(author, post.id, %{field => nil})

        assert {:error, %Ecto.Changeset{} = changeset} =
                 Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts())

        assert %{^field => ["can't be blank"]} =
                 changeset |> errors_on() |> Map.new(fn {k, v} -> {to_string(k), v} end)
      end

      refute Repo.get(Entry, "NoTE1111111")
    end

    test "leaves an existing note alone by default", %{scope: scope, post: post, author: author} do
      {:ok, :created, _} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      attrs = note_attrs(author, post.id, %{"content" => "Changed"})

      assert {:ok, :skipped, %Entry{content: "Lovely *walk*"}} =
               Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts())
    end

    test "replaces a note when asked, keeping its author", %{
      scope: scope,
      post: post,
      author: author
    } do
      {:ok, :created, _} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      {:ok, :created, other} =
        Imports.put_entry(scope, "NoTE2222222", note_attrs(author, post.id), entry_opts())

      attrs = note_attrs(author, other.id, %{"content" => "Changed"})

      assert {:ok, :overwritten, _} =
               Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts(overwrite: true))

      note = Repo.get!(Entry, "NoTE1111111")
      assert note.content == "Changed"
      assert note.author_uri == author.uri
      assert note.in_reply_to_uri == other.uri
      assert note.uri == "#{@base}/notes/NoTE1111111"
    end

    test "won't hand a note to another author", %{scope: scope, post: post, author: author} do
      {:ok, :created, _} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      attrs = note_attrs(scope.person, post.id, %{"content" => "Changed"})

      assert {:error, :conflict} =
               Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts(overwrite: true))

      note = Repo.get!(Entry, "NoTE1111111")
      assert note.content == "Lovely *walk*"
      assert note.author_uri == author.uri
    end

    test "won't replace a post with a note", %{scope: scope, post: post, author: author} do
      assert {:error, :conflict} =
               Imports.put_entry(
                 scope,
                 post.id,
                 note_attrs(author, post.id),
                 entry_opts(overwrite: true)
               )
    end

    test "won't replace a note with a post", %{scope: scope, post: post, author: author} do
      {:ok, :created, _} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      attrs = post_attrs(%{"place_ids" => [], "image_ids" => []})

      assert {:error, :conflict} =
               Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts(overwrite: true))

      assert Repo.get!(Entry, "NoTE1111111").type == :note
    end

    test "joins the thread a parent without a context answers", %{scope: scope, author: author} do
      parent =
        post_fixture(%{
          type: :note,
          context: nil,
          in_reply_to_uri: "https://example.com/posts/root"
        })

      {:ok, :created, note} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, parent.id), entry_opts())

      assert note.context == "https://example.com/posts/root"
    end

    test "refuses an unknown zone", %{scope: scope, post: post, author: author} do
      attrs = note_attrs(author, post.id, %{"published_tz" => "Not/AZone"})

      assert {:error, changeset} = Imports.put_entry(scope, "NoTE1111111", attrs, entry_opts())
      assert %{published_tz: ["is not a valid timezone"]} = errors_on(changeset)
    end

    test "won't replace a remote note", %{scope: scope, post: post, author: author} do
      post_fixture(%{id: "NoTE1111111", type: :note, origin: :remote, uri: "https://r.example/n"})

      assert {:error, :conflict} =
               Imports.put_entry(
                 scope,
                 "NoTE1111111",
                 note_attrs(author, post.id),
                 entry_opts(overwrite: true)
               )
    end

    test "broadcasts, delivers, and notifies nothing", %{scope: scope, post: post, author: author} do
      Entries.subscribe_to_feed()
      Phoenix.PubSub.subscribe(Revix.PubSub, "context:#{post.context}")
      drain_mailbox()
      notifications = Repo.aggregate(Notification, :count)

      {:ok, :created, _} =
        Imports.put_entry(scope, "NoTE1111111", note_attrs(author, post.id), entry_opts())

      refute_receive {_event, %Entry{id: "NoTE1111111"}}, 50
      refute_received {:email, _}
      assert all_enqueued() == []
      assert Repo.aggregate(Notification, :count) == notifications
    end
  end
end
