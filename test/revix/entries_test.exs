defmodule Revix.EntriesCheckinDisplayContentTest do
  use ExUnit.Case, async: true

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Places.Place

  @base %Entry{
    content: nil,
    content_html: nil,
    name: nil,
    place: nil,
    starts_at_local: nil,
    starts_at_utc: nil,
    starts_tz: nil
  }

  describe "checkin_display_content/1" do
    test "returns html content when present and non-blank" do
      checkin = %{@base | content: "Great place", content_html: "<p>Great place</p>"}
      assert Entries.Display.checkin_display_content(checkin) == "<p>Great place</p>"
    end

    test "falls back to plain content when html is nil" do
      checkin = %{@base | content: "Just text", content_html: nil}
      assert Entries.Display.checkin_display_content(checkin) == "Just text"
    end

    test "generates default when content is nil" do
      checkin = %{@base | name: "My Spot", starts_at_utc: ~U[2026-02-19 12:00:00Z]}

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into My Spot 2026-02-19 12:00 UTC."
    end

    test "generates default when content is blank whitespace" do
      checkin = %{
        @base
        | content: "   ",
          name: "My Spot",
          starts_at_utc: ~U[2026-02-19 12:00:00Z]
      }

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into My Spot 2026-02-19 12:00 UTC."
    end

    test "uses place name over entry name in default" do
      place = %Place{name: "Test Cafe", uri: nil, url: nil, coordinates: nil, content: nil}
      checkin = %{@base | name: "fallback", place: place, starts_at_utc: ~U[2026-02-19 12:00:00Z]}

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into Test Cafe 2026-02-19 12:00 UTC."
    end

    test "escapes a place name in the default line" do
      place = %Place{name: "Bob's <Bar> & Grill", uri: nil, url: nil, coordinates: nil}
      checkin = %{@base | place: place}

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into Bob&#39;s &lt;Bar&gt; &amp; Grill."
    end

    test "escapes plain content that has no HTML yet" do
      checkin = %{@base | content: "<img src=x onerror=alert(1)>", content_html: nil}

      assert Entries.Display.checkin_display_content(checkin) ==
               "&lt;img src=x onerror=alert(1)&gt;"
    end

    test "falls back to 'somewhere' when no name is available" do
      assert Entries.Display.checkin_display_content(@base) == "Checked into somewhere."
    end

    test "uses local wall clock time when starts_at_local and starts_tz are present" do
      checkin = %{
        @base
        | starts_at_local: ~N[2026-02-19 05:00:00],
          starts_tz: "America/Denver",
          starts_at_utc: ~U[2026-02-19 12:00:00Z]
      }

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into somewhere 2026-02-19 05:00 MST."
    end

    test "shows a repeated wall time by its UTC instant" do
      checkin = %{
        @base
        | starts_at_local: ~N[2026-11-01 01:30:00],
          starts_tz: "America/New_York",
          starts_at_utc: ~U[2026-11-01 06:30:00Z]
      }

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into somewhere 2026-11-01 01:30 EST."
    end

    test "shows a repeated wall time without UTC as its earlier instant" do
      checkin = %{
        @base
        | starts_at_local: ~N[2026-11-01 01:30:00],
          starts_tz: "America/New_York"
      }

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into somewhere 2026-11-01 01:30 EDT."
    end

    test "falls back to UTC when local time is unavailable" do
      checkin = %{@base | starts_at_utc: ~U[2026-02-19 12:00:00Z]}

      assert Entries.Display.checkin_display_content(checkin) ==
               "Checked into somewhere 2026-02-19 12:00 UTC."
    end
  end

  describe "authorize_view/2" do
    @author "https://revix.example/people/author"
    @published %Entry{author_uri: @author, published_at_utc: ~U[2026-01-01 00:00:00Z]}
    @draft %Entry{author_uri: @author, published_at_utc: nil}

    defp scope_for(uri), do: %Revix.People.Scope{person: %Revix.People.Person{uri: uri}}

    test "anyone may view a published entry" do
      assert Entries.authorize_view(@published, nil) == :ok

      assert Entries.authorize_view(@published, scope_for("https://revix.example/people/x")) ==
               :ok
    end

    test "the author may view their draft" do
      assert Entries.authorize_view(@draft, scope_for(@author)) == :ok
    end

    test "nobody else may view a draft" do
      assert Entries.authorize_view(@draft, nil) == {:error, :not_found}

      assert Entries.authorize_view(@draft, %Revix.People.Scope{person: nil}) ==
               {:error, :not_found}

      assert Entries.authorize_view(@draft, scope_for("https://revix.example/people/x")) ==
               {:error, :not_found}
    end
  end
end

defmodule Revix.EntriesTest do
  use Revix.DataCase, async: true

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.People
  alias Revix.People.Scope
  alias Revix.Repo

  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures
  import RevixWeb.CanonicalRoutes

  alias Revix.EntryPeople
  alias Revix.EntryPeople.EntryPerson

  defp create_comment(scope, checkin, attrs, opts \\ []) do
    uri_fn = fn id -> "https://example.com/notes/#{id}" end
    Entries.Notes.create_reply(scope, checkin, attrs, uri_fn, uri_fn, opts)
  end

  describe "get_local_checkins/0" do
    test "returns local checkins ordered most recent first" do
      old =
        checkin_fixture(%{
          starts_at_utc: ~U[2026-01-01 10:00:00Z],
          starts_at_local: ~N[2026-01-01 05:00:00]
        })

      new =
        checkin_fixture(%{
          starts_at_utc: ~U[2026-01-15 10:00:00Z],
          starts_at_local: ~N[2026-01-15 05:00:00]
        })

      assert [first, second] = Entries.get_local_checkins()
      assert first.id == new.id
      assert second.id == old.id
    end

    test "excludes remote checkins" do
      checkin_fixture(%{origin: :remote})

      assert [] = Entries.get_local_checkins()
    end

    test "excludes non-checkin entry types" do
      checkin_fixture(%{
        type: :note,
        place_uri: nil,
        starts_at_utc: nil,
        starts_at_local: nil,
        starts_tz: nil
      })

      assert [] = Entries.get_local_checkins()
    end

    test "returns empty list when no checkins exist" do
      assert [] = Entries.get_local_checkins()
    end
  end

  describe "get_local_checkins_for_place/1" do
    test "returns checkins for the given place" do
      place = %Revix.Places.Place{uri: "https://example.com/places/cafe"}
      checkin_fixture(%{place_uri: place.uri})
      checkin_fixture(%{place_uri: "https://example.com/places/other"})

      assert [entry] = Entries.get_local_checkins_for_place(place)
      assert entry.place_uri == place.uri
    end

    test "returns checkins ordered most recent first" do
      place = %Revix.Places.Place{uri: "https://example.com/places/cafe"}

      old =
        checkin_fixture(%{
          place_uri: place.uri,
          starts_at_utc: ~U[2026-01-01 10:00:00Z],
          starts_at_local: ~N[2026-01-01 05:00:00]
        })

      new =
        checkin_fixture(%{
          place_uri: place.uri,
          starts_at_utc: ~U[2026-01-15 10:00:00Z],
          starts_at_local: ~N[2026-01-15 05:00:00]
        })

      assert [first, second] = Entries.get_local_checkins_for_place(place)
      assert first.id == new.id
      assert second.id == old.id
    end

    test "excludes remote checkins for the place" do
      place = %Revix.Places.Place{uri: "https://example.com/places/cafe"}
      checkin_fixture(%{place_uri: place.uri, origin: :remote})

      assert [] = Entries.get_local_checkins_for_place(place)
    end

    test "returns empty list when no checkins exist for place" do
      place = %Revix.Places.Place{uri: "https://example.com/places/nowhere"}

      assert [] = Entries.get_local_checkins_for_place(place)
    end
  end

  describe "count_local_published_entries/0 and count_local_notes/0" do
    test "counts local published checkins and posts, excluding drafts, remotes, and tombstones" do
      scope = person_scope_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      _post = post_fixture(%{published_tz: "UTC"})

      _draft =
        checkin_fixture(%{
          place_uri: place.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      _remote = checkin_fixture(%{place_uri: place.uri, origin: :remote})

      {:ok, to_tombstone} =
        create_comment(scope, checkin, %{"content" => "bye", "published_tz" => "UTC"})

      # a tombstoned checkin should also be excluded
      {:ok, _} = Entries.tombstone_entry(checkin)
      {:ok, _} = Entries.tombstone_entry(to_tombstone)

      # checkin now tombstoned, so only the post remains
      assert Entries.count_local_published_entries() == 1
      # the one comment we made was tombstoned
      assert Entries.Notes.count_local_notes() == 0
    end

    test "counts only public checkins and posts" do
      post_fixture()
      for v <- [:instance, :followers, :private], do: post_fixture(%{visibility: v})

      assert Entries.count_local_published_entries() == 1
    end

    test "counts local non-tombstoned comments" do
      scope = person_scope_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, _} = create_comment(scope, checkin, %{"content" => "a", "published_tz" => "UTC"})
      {:ok, _} = create_comment(scope, checkin, %{"content" => "b", "published_tz" => "UTC"})

      assert Entries.Notes.count_local_notes() == 2
    end
  end

  describe "get_recent_checkins/1" do
    test "returns local checkins ordered most recent first" do
      old =
        checkin_fixture(%{
          starts_at_utc: ~U[2026-01-01 10:00:00Z],
          starts_at_local: ~N[2026-01-01 05:00:00]
        })

      new =
        checkin_fixture(%{
          starts_at_utc: ~U[2026-01-15 10:00:00Z],
          starts_at_local: ~N[2026-01-15 05:00:00]
        })

      assert [first, second] = Entries.get_recent_checkins()
      assert first.id == new.id
      assert second.id == old.id
    end

    test "respects the limit parameter" do
      for i <- 1..5 do
        checkin_fixture(%{
          starts_at_utc: DateTime.add(~U[2026-01-01 10:00:00Z], i, :day),
          starts_at_local: NaiveDateTime.add(~N[2026-01-01 05:00:00], i, :day)
        })
      end

      assert checkins = Entries.get_recent_checkins(3)
      assert length(checkins) == 3
    end

    test "defaults to 50 limit" do
      checkin_fixture()

      assert [_] = Entries.get_recent_checkins()
    end

    test "excludes remote checkins" do
      checkin_fixture(%{origin: :remote})

      assert [] = Entries.get_recent_checkins()
    end

    test "excludes non-checkin entry types" do
      checkin_fixture(%{
        type: :note,
        place_uri: nil,
        starts_at_utc: nil,
        starts_at_local: nil,
        starts_tz: nil
      })

      assert [] = Entries.get_recent_checkins()
    end

    test "returns empty list when no checkins exist" do
      assert [] = Entries.get_recent_checkins()
    end

    test "preloads place and author associations" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin_fixture(%{place_uri: place.uri})

      assert [checkin] = Entries.get_recent_checkins()
      assert %Revix.Places.Place{} = checkin.place
      assert %Revix.People.Person{} = checkin.author
    end

    test "with :before opt excludes checkins at or after the cursor" do
      old =
        checkin_fixture(%{
          starts_at_utc: ~U[2026-01-01 10:00:00Z],
          starts_at_local: ~N[2026-01-01 05:00:00]
        })

      _new =
        checkin_fixture(%{
          starts_at_utc: ~U[2026-01-15 10:00:00Z],
          starts_at_local: ~N[2026-01-15 05:00:00]
        })

      assert [checkin] = Entries.get_recent_checkins(50, before: ~U[2026-01-15 10:00:00Z])
      assert checkin.id == old.id
    end

    test "without :before opt returns all checkins regardless of recency" do
      checkin_fixture()
      assert [_] = Entries.get_recent_checkins(50, [])
    end
  end

  describe "companion preloads on checkin queries" do
    setup do
      author_scope = person_scope_fixture()
      companion = person_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: author_scope.person.uri})
      {:ok, _} = EntryPeople.add_companion(author_scope, checkin.uri, companion.uri)
      %{author_scope: author_scope, checkin: checkin, companion: companion, place: place}
    end

    test "get_recent_checkins/1 preloads companions with person", %{
      checkin: checkin,
      companion: companion
    } do
      assert [loaded] = Entries.get_recent_checkins()
      assert loaded.id == checkin.id
      assert [%EntryPerson{} = ep] = loaded.companions
      assert %Revix.People.Person{} = ep.person
      assert ep.person.id == companion.id
    end

    test "get_local_checkins/0 preloads companions with person", %{
      checkin: checkin,
      companion: companion
    } do
      assert [loaded] = Entries.get_local_checkins()
      assert loaded.id == checkin.id
      assert [%EntryPerson{} = ep] = loaded.companions
      assert ep.person.id == companion.id
    end

    test "get_local_checkin/1 preloads companions with person", %{
      checkin: checkin,
      companion: companion
    } do
      assert {:ok, loaded} = Entries.get_local_checkin(checkin.id)
      assert [%EntryPerson{} = ep] = loaded.companions
      assert %Revix.People.Person{} = ep.person
      assert ep.person.id == companion.id
    end

    test "get_local_checkins_for_place/1 preloads companions with person", %{
      checkin: checkin,
      companion: companion,
      place: place
    } do
      assert [loaded] = Entries.get_local_checkins_for_place(place)
      assert loaded.id == checkin.id
      assert [%EntryPerson{} = ep] = loaded.companions
      assert ep.person.id == companion.id
    end

    test "checkins with no companions have an empty companions list", %{place: place} do
      no_companion_checkin = checkin_fixture(%{place_uri: place.uri})
      assert {:ok, loaded} = Entries.get_local_checkin(no_companion_checkin.id)
      assert loaded.companions == []
    end

    test "companions list only includes companion-type entry_people", %{
      author_scope: author_scope,
      checkin: checkin
    } do
      assert {:ok, loaded} = Entries.get_local_checkin(checkin.id)
      assert Enum.all?(loaded.companions, &(&1.type == :companion))
      _ = author_scope
    end
  end

  describe "get_recent_checkins_for_person/2" do
    setup do
      person = person_fixture()
      other_person = person_fixture()
      place = place_fixture()
      %{person: person, other_person: other_person, place: place}
    end

    test "returns only checkins by the given person", %{
      person: person,
      other_person: other_person,
      place: place
    } do
      checkin_fixture(%{author_uri: person.uri, place_uri: place.uri})
      checkin_fixture(%{author_uri: other_person.uri, place_uri: place.uri})

      assert [checkin] = Entries.get_recent_checkins_for_person(person)
      assert checkin.author_uri == person.uri
    end

    test "returns empty list when person has no checkins", %{person: person} do
      assert [] = Entries.get_recent_checkins_for_person(person)
    end

    test "returns checkins ordered most recent first", %{person: person, place: place} do
      old =
        checkin_fixture(%{
          author_uri: person.uri,
          place_uri: place.uri,
          starts_at_utc: ~U[2026-01-01 10:00:00Z],
          starts_at_local: ~N[2026-01-01 05:00:00]
        })

      new =
        checkin_fixture(%{
          author_uri: person.uri,
          place_uri: place.uri,
          starts_at_utc: ~U[2026-01-15 10:00:00Z],
          starts_at_local: ~N[2026-01-15 05:00:00]
        })

      assert [first, second] = Entries.get_recent_checkins_for_person(person)
      assert first.id == new.id
      assert second.id == old.id
    end

    test "defaults to a limit of 50", %{person: person, place: place} do
      for i <- 1..60 do
        checkin_fixture(%{
          author_uri: person.uri,
          place_uri: place.uri,
          starts_at_utc: DateTime.add(~U[2026-01-01 10:00:00Z], i, :hour),
          starts_at_local: NaiveDateTime.add(~N[2026-01-01 05:00:00], i, :hour)
        })
      end

      assert checkins = Entries.get_recent_checkins_for_person(person)
      assert length(checkins) == 50
    end

    test "respects a custom limit in opts", %{person: person, place: place} do
      for i <- 1..10 do
        checkin_fixture(%{
          author_uri: person.uri,
          place_uri: place.uri,
          starts_at_utc: DateTime.add(~U[2026-01-01 10:00:00Z], i, :hour),
          starts_at_local: NaiveDateTime.add(~N[2026-01-01 05:00:00], i, :hour)
        })
      end

      assert checkins = Entries.get_recent_checkins_for_person(person, 3)
      assert length(checkins) == 3
    end

    test "with :before opt excludes checkins at or after the cursor", %{
      person: person,
      place: place
    } do
      old =
        checkin_fixture(%{
          author_uri: person.uri,
          place_uri: place.uri,
          starts_at_utc: ~U[2026-01-01 10:00:00Z],
          starts_at_local: ~N[2026-01-01 05:00:00]
        })

      _new =
        checkin_fixture(%{
          author_uri: person.uri,
          place_uri: place.uri,
          starts_at_utc: ~U[2026-01-15 10:00:00Z],
          starts_at_local: ~N[2026-01-15 05:00:00]
        })

      assert [checkin] =
               Entries.get_recent_checkins_for_person(person, 50,
                 before: ~U[2026-01-15 10:00:00Z]
               )

      assert checkin.id == old.id
    end

    test "excludes remote checkins", %{person: person, place: place} do
      checkin_fixture(%{author_uri: person.uri, place_uri: place.uri, origin: :remote})

      assert [] = Entries.get_recent_checkins_for_person(person)
    end

    test "excludes non-checkin entry types", %{person: person} do
      checkin_fixture(%{
        author_uri: person.uri,
        type: :note,
        place_uri: nil,
        starts_at_utc: nil,
        starts_at_local: nil,
        starts_tz: nil
      })

      assert [] = Entries.get_recent_checkins_for_person(person)
    end

    test "preloads place and author associations", %{person: person, place: place} do
      checkin_fixture(%{author_uri: person.uri, place_uri: place.uri})

      assert [checkin] = Entries.get_recent_checkins_for_person(person)
      assert %Revix.Places.Place{} = checkin.place
      assert %Revix.People.Person{} = checkin.author
    end
  end

  describe "create_local_checkin/3" do
    test "creates a local checkin with valid attributes" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)

      attrs = %{
        "starts_at_local" => recent,
        "starts_tz" => "Etc/UTC",
        "content" => "Great coffee here!"
      }

      assert {:ok, %Entry{} = entry} =
               Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2)

      assert entry.type == :checkin
      assert entry.origin == :local
      assert entry.author_uri == person.uri
      assert entry.place_uri == place.uri
      assert entry.content == "Great coffee here!"
      assert entry.content_html =~ "Great coffee here!"
      assert String.length(entry.id) == 11
      assert entry.uri =~ "/checkins/#{entry.id}"
      assert entry.url =~ "/checkins/#{entry.id}"
      assert String.starts_with?(entry.context, "tag:")
      assert %DateTime{} = entry.published_at_utc
      assert %NaiveDateTime{} = entry.published_at_local
      assert entry.published_tz == "Etc/UTC"
    end

    test "creates a checkin without content" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)

      attrs = %{
        "starts_at_local" => recent,
        "starts_tz" => "Etc/UTC"
      }

      assert {:ok, %Entry{} = entry} =
               Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2)

      assert entry.content == nil
      assert entry.content_html == nil
    end

    test "returns error with invalid timezone" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()

      attrs = %{
        "starts_at_local" => ~N[2026-02-16 10:30:00],
        "starts_tz" => "Invalid/Timezone"
      }

      assert {:error, changeset} =
               Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2)

      assert "is not a valid timezone" in errors_on(changeset).starts_tz
    end

    test "returns error without required fields" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()

      assert {:error, changeset} =
               Entries.create_local_checkin(scope, place, %{}, &checkin_uri/1, &checkin_url/2)

      assert "can't be blank" in errors_on(changeset).starts_at_local
      assert "can't be blank" in errors_on(changeset).starts_tz
    end
  end

  describe "create_local_checkin/3 — draft mode" do
    test "creates a draft checkin with nil published_at fields" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)

      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      assert {:ok, %Entry{} = entry} =
               Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
                 mode: :draft
               )

      assert entry.type == :checkin
      assert entry.starts_at_utc != nil
      assert entry.published_at_utc == nil
      assert entry.published_at_local == nil
      assert entry.published_tz == nil
    end

    test "draft checkin does not appear in get_local_checkins_for_place" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)

      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, _} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      assert Entries.get_local_checkins_for_place(place) == []
    end
  end

  describe "publish_local_checkin/1" do
    test "sets published_at fields from starts_tz" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)

      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, draft} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      assert {:ok, published} = Entries.publish_local_checkin(draft)

      assert %DateTime{} = published.published_at_utc
      assert %NaiveDateTime{} = published.published_at_local
      assert published.published_tz == "Etc/UTC"
    end

    test "published checkin appears in get_local_checkins_for_place" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)

      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, draft} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      {:ok, _published} = Entries.publish_local_checkin(draft)

      assert length(Entries.get_local_checkins_for_place(place)) == 1
    end
  end

  describe "publish_draft_checkin/1" do
    @draft_fields %{published_at_utc: nil, published_at_local: nil, published_tz: nil}

    defp draft_checkin do
      place = Revix.PlacesFixtures.place_fixture()
      checkin_fixture(Map.merge(@draft_fields, %{place_uri: place.uri}))
    end

    test "publishes the draft and delivers it once" do
      draft = draft_checkin()

      assert {:ok, %Entry{published_at_utc: %DateTime{}}} = Entries.publish_draft_checkin(draft)

      assert [_one] =
               all_enqueued(
                 worker: Revix.Workers.DeliverEntryWorker,
                 args: %{"entry_id" => draft.id, "activity_type" => "Create"}
               )
    end

    test "publishes the draft as it is now, not as it was loaded" do
      stale = draft_checkin()
      Repo.update!(Ecto.Changeset.change(stale, visibility: :private))

      assert {:ok, %Entry{visibility: :private}} = Entries.publish_draft_checkin(stale)
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "returns the check-in with its place, for its path" do
      draft = draft_checkin()

      assert {:ok, %Entry{place: %Revix.Places.Place{}}} = Entries.publish_draft_checkin(draft)
    end

    test "refuses a post" do
      post = draft_post_fixture()

      assert {:error, :not_found} = Entries.publish_draft_checkin(post)
      assert Repo.get!(Entry, post.id).published_at_utc == nil
    end

    test "refuses a deleted draft" do
      draft = draft_checkin()
      {:ok, _} = Entries.delete_entry(draft)

      assert {:error, :not_found} = Entries.publish_draft_checkin(draft)
    end

    test "announces the check-in on the feed, but not a refused one" do
      draft = draft_checkin()
      id = draft.id
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")

      {:ok, _} = Entries.publish_draft_checkin(draft)
      assert_receive {:checkin_created, %Entry{id: ^id}}

      {:error, :not_draft} = Entries.publish_draft_checkin(draft)
      refute_receive {:checkin_created, %Entry{id: ^id}}
    end

    test "refuses a draft published since it was loaded" do
      stale = draft_checkin()
      {:ok, first} = Entries.publish_draft_checkin(stale)

      assert {:error, :not_draft} = Entries.publish_draft_checkin(stale)

      assert Repo.get!(Entry, stale.id).published_at_utc == first.published_at_utc
      assert [_one] = all_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end
  end

  describe "publish_draft_post/4" do
    defp publish_post(post, tz),
      do: Entries.publish_draft_post(post, %{"published_tz" => tz}, &post_url/1)

    test "publishes the draft in the given zone and delivers it once" do
      draft = draft_post_fixture(%{name: "Hello"})

      assert {:ok, published} = publish_post(draft, "Asia/Tokyo")

      assert %DateTime{} = published.published_at_utc
      assert published.published_tz == "Asia/Tokyo"
      assert published.url == post_url(published)

      assert [_one] =
               all_enqueued(
                 worker: Revix.Workers.DeliverEntryWorker,
                 args: %{"entry_id" => draft.id, "activity_type" => "Create"}
               )
    end

    test "refuses a draft published since it was loaded" do
      stale = draft_post_fixture()
      {:ok, _first} = publish_post(stale, "Etc/UTC")

      assert {:error, :not_draft} = publish_post(stale, "Asia/Tokyo")

      assert Repo.get!(Entry, stale.id).published_tz == "Etc/UTC"
      assert [_one] = all_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "publishes the draft as it is now, not as it was loaded" do
      stale = draft_post_fixture(%{name: "Old name"})
      Repo.update!(Ecto.Changeset.change(stale, name: "New name", visibility: :private))

      assert {:ok, published} = publish_post(stale, "Etc/UTC")

      assert published.visibility == :private
      assert published.url =~ "/new-name"
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "announces the post on the feed, but not a refused one" do
      draft = draft_post_fixture()
      id = draft.id
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")

      {:ok, _} = publish_post(draft, "Etc/UTC")
      assert_receive {:post_created, %Entry{id: ^id}}

      {:error, :not_draft} = publish_post(draft, "Etc/UTC")
      refute_receive {:post_created, %Entry{id: ^id}}
    end

    test "refuses a check-in" do
      checkin = draft_checkin()

      assert {:error, :not_found} = publish_post(checkin, "Etc/UTC")
      assert Repo.get!(Entry, checkin.id).published_at_utc == nil
    end

    test "refuses a deleted draft" do
      draft = draft_post_fixture()
      {:ok, _} = Entries.delete_entry(draft)

      assert {:error, :not_found} = publish_post(draft, "Etc/UTC")
    end

    test "leaves an invalid draft unpublished and undelivered" do
      draft = draft_post_fixture()

      assert {:error, :invalid} = publish_post(draft, "Mars/Olympus_Mons")

      assert Repo.get!(Entry, draft.id).published_at_utc == nil
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end
  end

  describe "get_draft_checkins_for_person/1" do
    test "returns only unpublished checkins for the given person" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)
      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, draft} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      {:ok, _published} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2)

      drafts = Entries.get_draft_checkins_for_person(person)
      assert length(drafts) == 1
      assert hd(drafts).id == draft.id
    end

    test "does not return drafts from another person" do
      person = Revix.PeopleFixtures.person_fixture()
      other = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(other)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)
      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, _} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      assert Entries.get_draft_checkins_for_person(person) == []
    end
  end

  describe "delete_entry/1" do
    test "hard-deletes a draft checkin" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)
      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, draft} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      assert {:ok, _} = Entries.delete_entry(draft)
      assert {:error, :not_found} = Entries.get_local_checkin(draft.id)
    end

    test "hard-deletes a published checkin" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      assert {:ok, _} = Entries.delete_entry(checkin)
      assert {:error, :not_found} = Entries.get_local_checkin(checkin.id)
    end

    test "detaches the entry's images and deletes the orphaned ones" do
      checkin = checkin_fixture()
      image = Revix.MediaFixtures.image_fixture()
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: checkin.id, image_id: image.id})

      assert {:ok, _} = Entries.delete_entry(checkin)

      assert Revix.Media.get_images_for_entry(checkin.id) == []
      refute Repo.get(Revix.Media.Image, image.id)
    end

    test "hard-deletes a post" do
      post = post_fixture()

      assert {:ok, _} = Entries.delete_entry(post)
      assert {:error, :not_found} = Entries.get_local_post(post.id)
    end

    test "deletes the entry's place links and likes" do
      post = post_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      {:ok, _} = Revix.EntryPlaces.add_place(post.uri, place.uri)
      like = Revix.LikesFixtures.like_fixture(%{object_uri: post.uri})

      assert {:ok, _} = Entries.delete_entry(post)

      assert Revix.EntryPlaces.get_places_for_entry(post.uri) == []
      refute Repo.get(Revix.Likes.Like, like.id)
      assert Repo.get(Revix.Places.Place, place.id)
    end

    test "retracts pending notifications, even for a private entry" do
      post = post_fixture(%{visibility: :private})
      notification = Revix.NotificationsFixtures.notification_fixture(%{subject_uri: post.uri})

      assert {:ok, _} = Entries.delete_entry(post)

      refute Repo.get(Revix.Notifications.Notification, notification.id)
    end

    test "does not enqueue Delete activity for a draft" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)
      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, draft} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft,
          enqueue_delivery: false
        )

      Entries.delete_entry(draft)

      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "enqueues Delete activity for a published checkin" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      Entries.delete_entry(checkin)

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Delete"}
      )
    end

    test "cleans up entry_people companions on delete" do
      person = Revix.PeopleFixtures.person_fixture()
      other = Revix.PeopleFixtures.person_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: person.uri})
      scope = Revix.People.Scope.for_person(person)

      {:ok, _} = Revix.EntryPeople.add_companion(scope, checkin.uri, other.uri)
      assert Revix.EntryPeople.companion_of?(other.uri, checkin.uri)

      {:ok, _} = Entries.delete_entry(checkin)

      refute Revix.EntryPeople.companion_of?(other.uri, checkin.uri)
    end
  end

  describe "delete_entry/1 on a draft with comments" do
    setup do
      scope = person_scope_fixture()
      %{scope: scope, draft: draft_post_fixture(%{author_uri: scope.person.uri})}
    end

    defp remote_reply(parent, attrs \\ %{}) do
      %{
        type: :note,
        origin: :remote,
        author_uri: "https://remote.example.com/users/bob",
        in_reply_to_uri: parent.uri,
        context: nil
      }
      |> Map.merge(attrs)
      |> checkin_fixture()
    end

    defp deliveries,
      do: for(j <- all_enqueued(worker: Revix.Workers.DeliverEntryWorker), do: j.args)

    test "deletes them all, however deep, with their likes and links", %{
      scope: scope,
      draft: draft
    } do
      place = place_fixture()
      comment = draft_comment_fixture(scope, draft)
      remote = remote_reply(comment)

      {deepest, chain} =
        Enum.reduce(1..55, {remote, []}, fn _n, {parent, notes} ->
          note = remote_reply(parent)
          {note, [note | notes]}
        end)

      last = draft_comment_fixture(scope, deepest)
      like = Revix.LikesFixtures.like_fixture(%{object_uri: last.uri})
      {:ok, _} = Revix.EntryPlaces.add_place(last.uri, place.uri)

      assert {:ok, deleted} = Entries.delete_entry(draft)

      assert deleted.id == draft.id
      for note <- [draft, comment, remote, last | chain], do: refute(Repo.get(Entry, note.id))
      refute Repo.get(Revix.Likes.Like, like.id)
      assert Revix.EntryPlaces.get_places_for_entry(last.uri) == []
    end

    test "deletes a draft check-in's too", %{scope: scope} do
      draft =
        checkin_fixture(%{
          author_uri: scope.person.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      comment = draft_comment_fixture(scope, draft)

      assert {:ok, _} = Entries.delete_entry(draft)
      refute Repo.get(Entry, comment.id)
    end

    test "keeps comments of other conversations, even in the same context", %{
      scope: scope,
      draft: draft
    } do
      published = post_fixture(%{author_uri: scope.person.uri})
      doomed = draft_comment_fixture(scope, draft)

      kept = [
        published,
        remote_reply(published, %{context: draft.context}),
        remote_reply(%{uri: nil}, %{context: draft.context}),
        remote_reply(%{uri: "https://remote.example.com/notes/lost"}, %{context: draft.context}),
        post_fixture(%{context: draft.context}),
        post_fixture(%{in_reply_to_uri: draft.uri}),
        scope
        |> draft_comment_fixture(published)
        |> Map.fetch!(:id)
        |> then(&Repo.get!(Entry, &1))
      ]

      assert {:ok, _} = Entries.delete_entry(draft)

      refute Repo.get(Entry, doomed.id)
      for entry <- kept, do: assert(Repo.get(Entry, entry.id))
    end

    test "deletes their photos unless another entry uses them", %{scope: scope, draft: draft} do
      comment = draft_comment_fixture(scope, draft)
      [own, shared] = for _ <- 1..2, do: Revix.MediaFixtures.image_fixture()

      for {entry, image} <- [{comment, own}, {comment, shared}, {post_fixture(), shared}],
          do: Revix.MediaFixtures.entry_image_fixture(%{entry_id: entry.id, image_id: image.id})

      assert {:ok, _} = Entries.delete_entry(draft)

      refute Repo.get(Revix.Media.Image, own.id)
      assert Repo.get(Revix.Media.Image, shared.id)
    end

    test "withdraws only local comments not already deleted", %{scope: scope, draft: draft} do
      comment = draft_comment_fixture(scope, draft)
      answer = draft_comment_fixture(scope, remote_reply(comment))
      gone = draft_comment_fixture(scope, draft)

      gone
      |> Ecto.Changeset.change(tombstoned_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert {:ok, _} = Entries.delete_entry(draft)

      assert Enum.sort(Enum.map(deliveries(), & &1["uri"])) ==
               Enum.sort([comment.uri, answer.uri])

      for args <- deliveries() do
        assert args["activity_type"] == "Delete"
        assert args["author_uri"] == scope.person.uri
      end
    end

    test "withdraws nothing when the draft's visibility never leaves this site", %{scope: scope} do
      for visibility <- [:private, :instance] do
        draft = draft_post_fixture(%{author_uri: scope.person.uri, visibility: visibility})
        comment = draft_comment_fixture(scope, draft)

        assert {:ok, _} = Entries.delete_entry(draft)
        refute Repo.get(Entry, comment.id)
      end

      assert deliveries() == []
    end

    test "goes by the draft's visibility as stored, not as loaded", %{scope: scope, draft: draft} do
      draft_comment_fixture(scope, draft)
      {:ok, _} = Entries.update_draft_post(draft, %{"visibility" => "private"})

      assert {:ok, _} = Entries.delete_entry(draft)
      assert deliveries() == []
    end

    test "drops pending notifications about them", %{scope: scope, draft: draft} do
      notifications =
        for note <- [draft_comment_fixture(scope, draft), remote_reply(draft)],
            do: Revix.NotificationsFixtures.notification_fixture(%{subject_uri: note.uri})

      assert {:ok, _} = Entries.delete_entry(draft)

      for n <- notifications, do: refute(Repo.get(Revix.Notifications.Notification, n.id))
    end

    test "refuses a draft published since it was loaded, and keeps its comments", %{
      scope: scope,
      draft: draft
    } do
      comment = draft_comment_fixture(scope, draft)
      {:ok, _} = Entries.publish_draft_post(draft, %{"published_tz" => "Etc/UTC"}, &post_url/1)

      assert {:error, :not_draft} = Entries.delete_entry(draft)

      assert Repo.get(Entry, draft.id)
      assert Repo.get(Entry, comment.id)
    end

    test "says so when the draft is already gone", %{draft: draft} do
      {:ok, _} = Entries.delete_entry(draft)
      assert {:error, :not_found} = Entries.delete_entry(draft)
    end

    test "locks the entry before reading its comments", %{draft: draft} do
      test_pid = self()
      handler = "delete-lock-#{draft.id}"

      :telemetry.attach(
        handler,
        [:revix, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == test_pid, do: send(test_pid, {:query, query})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
      {:ok, _} = Entries.delete_entry(draft)

      assert_received {:query, "begin"}
      assert_received {:query, locking}
      assert locking =~ "FOR UPDATE"
    end

    test "leaves a published entry's comments", %{scope: scope} do
      post = post_fixture()
      comment = comment_fixture(scope, post)

      assert {:ok, _} = Entries.delete_entry(post)
      assert Repo.get(Entry, comment.id)
    end
  end

  describe "tombstone_entry/1" do
    test "sets tombstoned_at on a published checkin" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      assert {:ok, tombstoned} = Entries.tombstone_entry(checkin)
      assert tombstoned.tombstoned_at
      assert {:ok, reloaded} = Entries.get_local_checkin(checkin.id)
      assert reloaded.tombstoned_at
    end

    test "sets tombstoned_at on a published post" do
      post = post_fixture()

      assert {:ok, tombstoned} = Entries.tombstone_entry(post)
      assert tombstoned.tombstoned_at
    end

    test "rejects an unpublished (draft) checkin" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)
      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, draft} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      assert {:error, :not_published} = Entries.tombstone_entry(draft)
    end

    test "enqueues a Delete activity" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      Entries.tombstone_entry(checkin)

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Delete"}
      )
    end

    test "tombstones a comment regardless of its (always-set) published state" do
      scope = person_scope_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "To tombstone", "published_tz" => "UTC"})

      assert {:ok, tombstoned} = Entries.tombstone_entry(comment)
      assert tombstoned.tombstoned_at
      assert {:ok, reloaded} = Entries.Notes.get_note(comment.id)
      assert reloaded.tombstoned_at
    end

    test "keeps the tombstoned checkin's content intact" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, content: "Still here"})

      {:ok, tombstoned} = Entries.tombstone_entry(checkin)

      assert tombstoned.content == "Still here"
    end

    test "removes a tombstoned comment's images and deletes the orphaned files" do
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin_fixture())
      image = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: comment.id, image_id: image.id})

      assert {:ok, _} = Entries.tombstone_entry(comment)

      assert Revix.Media.get_images_for_entry(comment.id) == []
      refute Repo.get(Revix.Media.Image, image.id)
    end

    test "removes a tombstoned checkin's images" do
      checkin = checkin_fixture()
      image = Revix.MediaFixtures.image_fixture()
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: checkin.id, image_id: image.id})

      assert {:ok, _} = Entries.tombstone_entry(checkin)

      assert Revix.Media.get_images_for_entry(checkin.id) == []
      refute Repo.get(Revix.Media.Image, image.id)
    end

    test "keeps an image another entry still uses" do
      checkin = checkin_fixture()
      other = post_fixture()
      image = Revix.MediaFixtures.image_fixture()
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: checkin.id, image_id: image.id})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: other.id, image_id: image.id})

      assert {:ok, _} = Entries.tombstone_entry(checkin)

      assert Revix.Media.get_images_for_entry(checkin.id) == []
      assert [%{id: id}] = Revix.Media.get_images_for_entry(other.id)
      assert id == image.id
    end

    test "leaves an entry's images alone when tombstoning is refused" do
      person = Revix.PeopleFixtures.person_fixture()
      scope = Revix.People.Scope.for_person(person)
      place = Revix.PlacesFixtures.place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)
      attrs = %{"starts_at_local" => recent, "starts_tz" => "Etc/UTC"}

      {:ok, draft} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :draft
        )

      image = Revix.MediaFixtures.image_fixture()
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: draft.id, image_id: image.id})

      assert {:error, :not_published} = Entries.tombstone_entry(draft)
      assert [_] = Revix.Media.get_images_for_entry(draft.id)
    end

    test "excludes tombstoned checkins from published listings" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, _tombstoned} = Entries.tombstone_entry(checkin)

      refute checkin.id in Enum.map(Entries.get_local_checkins(), & &1.id)
      refute checkin.id in Enum.map(Entries.get_recent_checkins(), & &1.id)
    end

    test "excludes tombstoned posts from published listings" do
      post = post_fixture()

      {:ok, _tombstoned} = Entries.tombstone_entry(post)

      refute post.id in Enum.map(Entries.get_recent_posts(), & &1.id)
    end

    test "excludes tombstoned comments from recent-comments listings" do
      scope = person_scope_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Gone soon", "published_tz" => "UTC"})

      {:ok, _tombstoned} = Entries.tombstone_entry(comment)

      refute comment.id in Enum.map(Entries.Notes.get_recent_notes_for_feed(), & &1.id)
    end

    test "a tombstoned mid-thread comment still surfaces in get_conversation/1 so replies stay reachable" do
      scope = person_scope_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, parent} =
        create_comment(scope, checkin, %{"content" => "Parent", "published_tz" => "UTC"})

      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          parent,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      {:ok, _tombstoned} = Entries.tombstone_entry(parent)

      tree = Entries.Conversations.get_conversation(checkin)
      assert length(tree) == 2

      top_level = Enum.find(tree, &(&1.id == parent.id))
      assert top_level.tombstoned_at
      assert Enum.any?(tree, &(&1.id == reply.id))
    end
  end

  describe "change_checkin/2" do
    test "returns a changeset" do
      changeset = Entries.change_checkin(:owner)
      assert %Ecto.Changeset{} = changeset
    end

    test "pre-populates attrs when provided" do
      changeset = Entries.change_checkin(:owner, %{"content" => "hello"})
      assert Ecto.Changeset.get_change(changeset, :content) == "hello"
    end
  end

  describe "change_checkin_for_update/1" do
    test "returns a changeset for the given entry" do
      checkin = checkin_fixture()
      assert %Ecto.Changeset{data: %Entry{}} = Entries.change_checkin_for_update(checkin)
    end

    test "changeset data matches the provided entry" do
      checkin = checkin_fixture()
      changeset = Entries.change_checkin_for_update(checkin)
      assert changeset.data.id == checkin.id
    end
  end

  describe "update_local_checkin/2" do
    test "updates the content of a checkin" do
      checkin = checkin_fixture()
      assert {:ok, updated} = Entries.update_local_checkin(checkin, %{"content" => "Updated!"})
      assert updated.content == "Updated!"
      assert updated.content_html =~ "Updated!"
    end

    test "clears content when given an empty string" do
      checkin = checkin_fixture(%{content: "original"})
      assert {:ok, updated} = Entries.update_local_checkin(checkin, %{"content" => ""})
      assert updated.content == nil
    end

    test "persists changes to the database" do
      checkin = checkin_fixture()
      assert {:ok, _} = Entries.update_local_checkin(checkin, %{"content" => "Persisted"})
      {:ok, reloaded} = Entries.get_local_checkin(checkin.id)
      assert reloaded.content == "Persisted"
    end

    test "owner starts_tz change does not affect published_at_utc" do
      checkin = checkin_fixture()
      original_published_utc = checkin.published_at_utc

      assert {:ok, updated} =
               Entries.update_local_checkin(
                 checkin,
                 %{"starts_at_local" => ~N[2026-01-01 12:00:00], "starts_tz" => "America/Denver"},
                 :owner
               )

      assert updated.published_at_utc == original_published_utc
    end

    test "sets modified_at_utc on successful update" do
      checkin = checkin_fixture()
      assert is_nil(checkin.modified_at_utc)

      assert {:ok, updated} = Entries.update_local_checkin(checkin, %{"content" => "Edited"})
      assert %DateTime{} = updated.modified_at_utc
    end
  end

  describe "update delivery window" do
    defp published_days_ago(days),
      do: %{published_at_utc: DateTime.add(DateTime.utc_now(:second), -days * 86_400)}

    test "federates an Update for an entry published within the window" do
      checkin = checkin_fixture(published_days_ago(29))
      assert {:ok, _} = Entries.update_local_checkin(checkin, %{"content" => "Edited"})

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Update"}
      )
    end

    test "holds back the Update for an entry published past the window" do
      checkin = checkin_fixture(published_days_ago(31))
      assert {:ok, _} = Entries.update_local_checkin(checkin, %{"content" => "Edited"})
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "holds back a comment edit past the window" do
      post = post_fixture(published_days_ago(31))
      Entries.enqueue_delivery(%{post | type: :note}, "Update")
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "still federates a Delete for an entry published past the window" do
      checkin = checkin_fixture(published_days_ago(31))
      Entries.delete_entry(checkin)

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Delete"}
      )
    end
  end

  describe "get_entry_by_uri/1" do
    test "returns ok with the entry for a valid uri" do
      checkin = checkin_fixture()
      assert {:ok, %Entry{} = found} = Entries.get_entry_by_uri(checkin.uri)
      assert found.id == checkin.id
    end

    test "returns error not_found for a nonexistent uri" do
      assert {:error, :not_found} = Entries.get_entry_by_uri("https://example.com/missing")
    end

    test "works for any entry type, not just checkins" do
      note =
        checkin_fixture(%{
          type: :note,
          place_uri: nil,
          starts_at_utc: nil,
          starts_at_local: nil,
          starts_tz: nil
        })

      assert {:ok, found} = Entries.get_entry_by_uri(note.uri)
      assert found.id == note.id
    end
  end

  describe "get_entry_context_uri/1" do
    test "returns the entry's own URI for a top-level checkin" do
      checkin = checkin_fixture()
      assert Entries.get_entry_context_uri(checkin.uri) == checkin.context
    end

    test "returns the root checkin context for a comment" do
      scope = person_scope_fixture()
      checkin = checkin_fixture()
      comment = comment_fixture(scope, checkin)
      assert Entries.get_entry_context_uri(comment.uri) == checkin.context
    end

    test "returns nil for an unknown URI" do
      assert Entries.get_entry_context_uri("https://example.com/nonexistent") == nil
    end

    test "returns the entry's own URI when context is nil" do
      checkin = checkin_fixture()
      Repo.update_all(from(e in Entry, where: e.id == ^checkin.id), set: [context: nil])
      assert Entries.get_entry_context_uri(checkin.uri) == checkin.uri
    end
  end

  describe "get_local_checkin/1" do
    test "returns ok with the checkin for a valid id" do
      checkin = checkin_fixture()

      assert {:ok, %Entry{} = found} = Entries.get_local_checkin(checkin.id)
      assert found.id == checkin.id
    end

    test "returns error not_found for nonexistent id" do
      assert {:error, :not_found} = Entries.get_local_checkin("11111111111")
    end

    test "returns error not_found for a remote checkin" do
      checkin = checkin_fixture(%{origin: :remote})

      assert {:error, :not_found} = Entries.get_local_checkin(checkin.id)
    end

    test "returns error not_found for a non-checkin entry" do
      entry =
        checkin_fixture(%{
          type: :note,
          place_uri: nil,
          starts_at_utc: nil,
          starts_at_local: nil,
          starts_tz: nil
        })

      assert {:error, :not_found} = Entries.get_local_checkin(entry.id)
    end

    test "returns error not_found for a malformed id" do
      assert {:error, :not_found} = Entries.get_local_checkin("not-valid-id")
    end
  end

  describe "create_comment/5" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      %{scope: scope, checkin: checkin}
    end

    test "creates a :note entry with correct fields", %{scope: scope, checkin: checkin} do
      assert {:ok, %Entry{} = comment} =
               create_comment(scope, checkin, %{
                 "content" => "Great place!",
                 "published_tz" => "America/New_York"
               })

      assert comment.type == :note
      assert comment.origin == :local
      assert comment.author_uri == scope.person.uri
      assert comment.in_reply_to_uri == checkin.uri
      assert comment.context == checkin.context
      assert comment.published_tz == "America/New_York"
      assert comment.published_at_utc != nil
      assert comment.published_at_local != nil
      assert comment.content == "Great place!"
      assert comment.content_html != nil
      assert String.contains?(comment.uri, "/notes/")
    end

    test "enforces comment_max_length for :user role", %{scope: scope, checkin: checkin} do
      long_content = String.duplicate("a", 2001)

      assert {:error, changeset} =
               create_comment(scope, checkin, %{
                 "content" => long_content,
                 "published_tz" => "UTC"
               })

      assert %{content: [_ | _]} = errors_on(changeset)
    end

    test "allows content over limit for :owner role", %{checkin: checkin} do
      owner_person = person_fixture()
      {:ok, owner_person} = People.set_person_role(owner_person, :owner)
      owner_scope = Scope.for_person(owner_person)
      long_content = String.duplicate("a", 2001)

      assert {:ok, comment} =
               create_comment(owner_scope, checkin, %{
                 "content" => long_content,
                 "published_tz" => "UTC"
               })

      assert String.length(comment.content) == 2001
    end

    test "requires content", %{scope: scope, checkin: checkin} do
      assert {:error, changeset} =
               create_comment(scope, checkin, %{
                 "content" => "",
                 "published_tz" => "UTC"
               })

      assert %{content: [_ | _]} = errors_on(changeset)
    end

    test "allows empty content when allow_empty_content: true", %{scope: scope, checkin: checkin} do
      assert {:ok, %Entry{} = comment} =
               create_comment(
                 scope,
                 checkin,
                 %{"content" => "", "published_tz" => "UTC"},
                 allow_empty_content: true
               )

      assert comment.type == :note
      assert comment.content == nil
      assert comment.content_html == nil
    end

    test "still requires published_tz with allow_empty_content: true", %{
      scope: scope,
      checkin: checkin
    } do
      assert {:error, changeset} =
               create_comment(
                 scope,
                 checkin,
                 %{"content" => ""},
                 allow_empty_content: true
               )

      assert %{published_tz: [_ | _]} = errors_on(changeset)
    end

    test "requires published_tz", %{scope: scope, checkin: checkin} do
      assert {:error, changeset} =
               create_comment(scope, checkin, %{"content" => "Hello"})

      assert %{published_tz: [_ | _]} = errors_on(changeset)
    end

    test "announce: false neither broadcasts nor enqueues delivery", %{
      scope: scope,
      checkin: checkin
    } do
      Entries.subscribe_to_context(checkin.context)
      Entries.subscribe_to_feed()

      assert {:ok, %Entry{}} =
               create_comment(
                 scope,
                 checkin,
                 %{"content" => "Quiet", "published_tz" => "UTC"},
                 announce: false
               )

      refute_received {:note_created, _}
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "announce_note_created/1 broadcasts and enqueues Create", %{
      scope: scope,
      checkin: checkin
    } do
      {:ok, comment} =
        create_comment(
          scope,
          checkin,
          %{"content" => "Later", "published_tz" => "UTC"},
          announce: false
        )

      Entries.subscribe_to_context(checkin.context)
      Entries.subscribe_to_feed()

      assert {:ok, announced} = Entries.Notes.announce_note_created(comment)
      assert announced.author.uri == scope.person.uri

      id = comment.id
      assert_received {:note_created, %Entry{id: ^id}}
      assert_received {:note_created, %Entry{id: ^id}}

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => id, "activity_type" => "Create"}
      )
    end
  end

  describe "get_replies_for_entry/1" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      %{scope: scope, checkin: checkin}
    end

    test "returns comments in forward chronological order", %{scope: scope, checkin: checkin} do
      t1 = ~U[2024-01-01 10:00:00Z]
      t2 = ~U[2024-01-01 11:00:00Z]

      {:ok, first} =
        create_comment(scope, checkin, %{"content" => "First", "published_tz" => "UTC"})

      {:ok, second} =
        create_comment(scope, checkin, %{"content" => "Second", "published_tz" => "UTC"})

      Revix.Repo.update!(Ecto.Changeset.change(first, published_at_utc: t1))
      Revix.Repo.update!(Ecto.Changeset.change(second, published_at_utc: t2))

      comments = Entries.Notes.get_replies_for_entry(checkin.uri)

      assert length(comments) == 2
      assert hd(comments).id == first.id
      assert List.last(comments).id == second.id
    end

    test "only returns comments for the given entry", %{scope: scope, checkin: checkin} do
      other_checkin = checkin_fixture(%{place_uri: "https://example.com/places/other"})

      create_comment(scope, checkin, %{
        "content" => "For checkin",
        "published_tz" => "UTC"
      })

      create_comment(scope, other_checkin, %{
        "content" => "Other",
        "published_tz" => "UTC"
      })

      comments = Entries.Notes.get_replies_for_entry(checkin.uri)
      assert length(comments) == 1
      assert hd(comments).content == "For checkin"
    end

    test "leaves out tombstoned comments", %{scope: scope, checkin: checkin} do
      {:ok, kept} =
        create_comment(scope, checkin, %{"content" => "Kept", "published_tz" => "UTC"})

      {:ok, gone} =
        create_comment(scope, checkin, %{"content" => "Gone", "published_tz" => "UTC"})

      {:ok, _} = Entries.tombstone_entry(gone)

      assert Enum.map(Entries.Notes.get_replies_for_entry(checkin.uri), & &1.id) == [kept.id]
    end

    test "preloads author", %{scope: scope, checkin: checkin} do
      create_comment(scope, checkin, %{"content" => "Hello", "published_tz" => "UTC"})
      [comment] = Entries.Notes.get_replies_for_entry(checkin.uri)
      assert comment.author != nil
      assert comment.author.uri == scope.person.uri
    end
  end

  describe "update_comment/4" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Original", "published_tz" => "UTC"})

      %{scope: scope, checkin: checkin, comment: comment}
    end

    test "updates content and content_html", %{scope: scope, comment: comment} do
      assert {:ok, updated} =
               Entries.Notes.update_note(scope, comment, %{"content" => "Updated text"})

      assert updated.content == "Updated text"
      assert String.contains?(updated.content_html, "Updated text")
    end

    test "requires content to be non-empty", %{scope: scope, comment: comment} do
      assert {:error, changeset} =
               Entries.Notes.update_note(scope, comment, %{"content" => ""})

      assert %{content: [_ | _]} = errors_on(changeset)
    end

    test "content update preserves published_at_utc", %{scope: scope, comment: comment} do
      original_utc = comment.published_at_utc

      assert {:ok, updated} =
               Entries.Notes.update_note(scope, comment, %{"content" => "Edited"})

      assert updated.published_at_utc == original_utc
    end

    test "sets modified_at_utc on successful update", %{scope: scope, comment: comment} do
      assert is_nil(comment.modified_at_utc)

      assert {:ok, updated} =
               Entries.Notes.update_note(scope, comment, %{"content" => "Edited"})

      assert %DateTime{} = updated.modified_at_utc
    end

    test "does not set modified_at_utc when content is invalid", %{scope: scope, comment: comment} do
      assert {:error, _} = Entries.Notes.update_note(scope, comment, %{"content" => ""})
    end

    test "enforces comment_max_length for :user role", %{scope: scope, comment: comment} do
      max = Entries.Notes.note_max_length(scope)
      too_long = String.duplicate("a", max + 1)

      assert {:error, changeset} =
               Entries.Notes.update_note(scope, comment, %{"content" => too_long})

      assert %{content: ["should be at most " <> _]} = errors_on(changeset)
      assert Repo.get!(Entry, comment.id).content == "Original"
    end

    test "accepts content exactly at comment_max_length", %{scope: scope, comment: comment} do
      at_limit = String.duplicate("a", Entries.Notes.note_max_length(scope))

      assert {:ok, updated} =
               Entries.Notes.update_note(scope, comment, %{"content" => at_limit})

      assert updated.content == at_limit
    end

    test "allows content over the limit for :owner role", %{comment: comment} do
      {:ok, owner} = People.set_person_role(person_fixture(), :owner)
      owner_scope = Scope.for_person(owner)
      long = String.duplicate("a", 2001)

      assert {:ok, updated} =
               Entries.Notes.update_note(owner_scope, comment, %{"content" => long})

      assert String.length(updated.content) == 2001
    end

    test "allow_empty_content saves an image-only comment with no text", %{
      scope: scope,
      checkin: checkin
    } do
      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "", "published_tz" => "UTC"},
          allow_empty_content: true
        )

      assert {:error, _} = Entries.Notes.update_note(scope, comment, %{})

      assert {:ok, updated} =
               Entries.Notes.update_note(scope, comment, %{}, allow_empty_content: true)

      assert %DateTime{} = updated.modified_at_utc
    end

    test "clearing the text with allow_empty_content clears content_html too", %{
      scope: scope,
      comment: comment
    } do
      assert {:ok, updated} =
               Entries.Notes.update_note(scope, comment, %{"content" => ""},
                 allow_empty_content: true
               )

      assert updated.content == nil
      assert updated.content_html == nil
      assert Repo.get!(Entry, comment.id).content_html == nil
    end

    test "announce: false neither broadcasts nor enqueues delivery", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      Entries.subscribe_to_context(checkin.context)

      assert {:ok, _} =
               Entries.Notes.update_note(scope, comment, %{"content" => "Quiet"}, announce: false)

      refute_received {:note_updated, _}

      refute_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => comment.id, "activity_type" => "Update"}
      )
    end

    test "announce_note_updated/1 broadcasts and enqueues Update", %{
      checkin: checkin,
      comment: comment
    } do
      Entries.subscribe_to_context(checkin.context)

      assert {:ok, ^comment} = Entries.Notes.announce_note_updated(comment)

      id = comment.id
      assert_received {:note_updated, %Entry{id: ^id}}

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => id, "activity_type" => "Update"}
      )
    end
  end

  describe "get_comment/1" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Hi", "published_tz" => "UTC"})

      %{comment: comment}
    end

    test "returns ok with the comment for a valid id", %{comment: comment} do
      assert {:ok, %Entry{} = found} = Entries.Notes.get_note(comment.id)
      assert found.id == comment.id
    end

    test "returns error not_found for a nonexistent id" do
      assert {:error, :not_found} = Entries.Notes.get_note("11111111111")
    end

    test "returns error not_found for an entry that is not a note" do
      checkin = checkin_fixture()
      assert {:error, :not_found} = Entries.Notes.get_note(checkin.id)
    end

    test "returns error not_found for a malformed id" do
      assert {:error, :not_found} = Entries.Notes.get_note("not-valid-id")
    end
  end

  describe "backfill_timezone/3" do
    # Denver, CO coordinates used as the default place in fixtures
    @denver_coords %Geo.Point{coordinates: {-104.9903, 39.7392}, srid: 4326}
    # Boulder, CO (~40km from Denver)
    @boulder_coords %Geo.Point{coordinates: {-105.2705, 40.0150}, srid: 4326}

    defp utc_checkin_fixture(place, overrides \\ %{}) do
      checkin_fixture(
        Map.merge(
          %{
            place_uri: place.uri,
            starts_at_utc: ~U[2026-01-15 15:30:00Z],
            starts_at_local: ~N[2026-01-15 15:30:00],
            starts_tz: "Etc/UTC",
            published_at_utc: ~U[2026-01-15 16:00:00Z],
            published_at_local: ~N[2026-01-15 16:00:00],
            published_tz: "Etc/UTC"
          },
          overrides
        )
      )
    end

    test "returns error for an invalid timezone" do
      assert {:error, :invalid_timezone} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "Not/ATimezone")
    end

    test "updates starts and published local times and tz fields for a checkin within radius" do
      place = place_fixture(%{coordinates: @denver_coords})
      checkin = utc_checkin_fixture(place)

      assert {:ok, 1} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver")

      updated = Repo.get!(Entry, checkin.id)
      assert updated.starts_tz == "America/Denver"
      assert updated.published_tz == "America/Denver"
      # America/Denver is UTC-7 in winter; 15:30 UTC = 08:30 local
      assert updated.starts_at_local == ~N[2026-01-15 08:30:00]
      # 16:00 UTC = 09:00 local
      assert updated.published_at_local == ~N[2026-01-15 09:00:00]
    end

    test "updates ends fields when ends_at_utc is present" do
      place = place_fixture(%{coordinates: @denver_coords})

      checkin =
        utc_checkin_fixture(place, %{
          ends_at_utc: ~U[2026-01-15 17:00:00Z],
          ends_at_local: ~N[2026-01-15 17:00:00],
          ends_tz: "Etc/UTC"
        })

      assert {:ok, 1} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver")

      updated = Repo.get!(Entry, checkin.id)
      assert updated.ends_tz == "America/Denver"
      # 17:00 UTC = 10:00 local (UTC-7)
      assert updated.ends_at_local == ~N[2026-01-15 10:00:00]
    end

    test "does not update ends fields when ends_at_utc is nil" do
      place = place_fixture(%{coordinates: @denver_coords})
      checkin = utc_checkin_fixture(place)

      assert {:ok, 1} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver")

      updated = Repo.get!(Entry, checkin.id)
      assert updated.ends_tz == nil
      assert updated.ends_at_local == nil
    end

    test "skips checkins outside the radius" do
      near_place = place_fixture(%{coordinates: @denver_coords})
      far_place = place_fixture(%{coordinates: @boulder_coords})

      utc_checkin_fixture(near_place)
      far_checkin = utc_checkin_fixture(far_place)

      # default 20km radius — Boulder (~40km) should be excluded
      assert {:ok, 1} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver")

      not_updated = Repo.get!(Entry, far_checkin.id)
      assert not_updated.starts_tz == "Etc/UTC"
    end

    test "skips checkins with a non-UTC timezone" do
      place = place_fixture(%{coordinates: @denver_coords})

      already_set =
        utc_checkin_fixture(place, %{
          starts_tz: "America/Chicago",
          published_tz: "America/Chicago"
        })

      assert {:ok, 0} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver")

      not_updated = Repo.get!(Entry, already_set.id)
      assert not_updated.starts_tz == "America/Chicago"
    end

    test "returns correct count when multiple checkins are updated" do
      place = place_fixture(%{coordinates: @denver_coords})
      utc_checkin_fixture(place)
      utc_checkin_fixture(place)
      utc_checkin_fixture(place)

      assert {:ok, 3} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver")
    end

    test "accepts a %Place{} struct as source" do
      place = place_fixture(%{coordinates: @denver_coords})
      checkin = utc_checkin_fixture(place)

      assert {:ok, 1} = Entries.TimezoneBackfill.backfill_timezone(place, "America/Denver")

      updated = Repo.get!(Entry, checkin.id)
      assert updated.starts_tz == "America/Denver"
    end

    test "respects custom radius option" do
      near_place = place_fixture(%{coordinates: @denver_coords})
      # ~40km away
      far_place = place_fixture(%{coordinates: @boulder_coords})

      utc_checkin_fixture(near_place)
      utc_checkin_fixture(far_place)

      # 50km radius should include both
      assert {:ok, 2} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver",
                 radius: 50_000
               )
    end

    test "returns {:ok, 0} when no matching checkins exist" do
      assert {:ok, 0} =
               Entries.TimezoneBackfill.backfill_timezone({39.7392, -104.9903}, "America/Denver")
    end
  end

  describe "create_reply/6 under a draft" do
    setup do
      scope = person_scope_fixture()
      %{scope: scope, draft: draft_post_fixture(%{author_uri: scope.person.uri})}
    end

    defp reply_to(parent, scope, opts \\ []) do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end
      attrs = %{"content" => "Too soon", "published_tz" => "UTC"}
      Entries.Notes.create_reply(scope, parent, attrs, uri_fn, uri_fn, opts)
    end

    test "is refused, and nothing is stored, broadcast or delivered", %{
      scope: scope,
      draft: draft
    } do
      Entries.subscribe_to_feed()

      assert reply_to(draft, scope) == {:error, :not_published}
      assert reply_to(draft, scope, announce: false) == {:error, :not_published}

      refute Repo.get_by(Entry, in_reply_to_uri: draft.uri)
      draft_uri = draft.uri
      refute_received {:note_created, %Entry{in_reply_to_uri: ^draft_uri}}
      assert all_enqueued(worker: Revix.Workers.DeliverEntryWorker) == []
    end

    test "is refused for a draft check-in", %{scope: scope} do
      draft =
        checkin_fixture(%{
          author_uri: scope.person.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      assert reply_to(draft, scope) == {:error, :not_published}
    end

    test "is refused below a comment the draft already has", %{scope: scope, draft: draft} do
      comment = draft_comment_fixture(scope, draft)

      assert reply_to(comment, scope) == {:error, :not_published}
    end

    test "is allowed below an erased comment on a published post", %{scope: scope} do
      note = draft_comment_fixture(scope, erased_comment_fixture(scope, post_fixture()))

      assert {:ok, %Entry{}} = reply_to(note, scope)
    end

    test "is refused below a comment left by a deleted draft", %{scope: scope} do
      comment = draft_comment_fixture(scope, deleted_draft_fixture())

      assert reply_to(comment, scope) == {:error, :not_published}
    end

    test "leaves replies to an undated remote note alone", %{scope: scope} do
      parent = undated_remote_note_fixture()

      assert {:ok, %Entry{in_reply_to_uri: uri}} = reply_to(parent, scope)
      assert uri == parent.uri
    end
  end

  describe "create_reply/5" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Top-level", "published_tz" => "UTC"})

      %{scope: scope, checkin: checkin, comment: comment}
    end

    test "creates a reply with in_reply_to_uri pointing to the parent comment", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      assert {:ok, %Entry{} = reply} =
               Entries.Notes.create_reply(
                 scope,
                 comment,
                 %{"content" => "A reply", "published_tz" => "UTC"},
                 uri_fn,
                 uri_fn
               )

      assert reply.type == :note
      assert reply.in_reply_to_uri == comment.uri
      assert reply.context == checkin.context
      assert reply.author_uri == scope.person.uri
      assert reply.content == "A reply"
    end

    test "preserves the checkin context URI from the parent comment", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      assert reply.context == checkin.context
    end

    test "enforces comment_max_length for :user role", %{scope: scope, comment: comment} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end
      long_content = String.duplicate("a", 2001)

      assert {:error, changeset} =
               Entries.Notes.create_reply(
                 scope,
                 comment,
                 %{"content" => long_content, "published_tz" => "UTC"},
                 uri_fn,
                 uri_fn
               )

      assert %{content: [_ | _]} = errors_on(changeset)
    end

    test "preloads author on success", %{scope: scope, comment: comment} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      assert %Revix.People.Person{} = reply.author
    end

    test "broadcasts :note_created on the context topic", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end
      Entries.subscribe_to_context(checkin.context)

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      assert_receive {:note_created, received}
      assert received.id == reply.id
    end

    test "uses in_reply_to_uri as context fallback when parent context is nil", %{
      scope: scope,
      checkin: checkin
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      # Simulate a remote comment with nil context (e.g., arrived before Fix 3)
      {:ok, remote_comment} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/nil-parent",
          url: "https://remote.example.com/notes/nil-parent",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Remote with nil context",
          in_reply_to_uri: checkin.uri,
          context: nil,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          remote_comment,
          %{"content" => "Local reply to nil-context remote", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      # context falls back to parent's in_reply_to_uri, which is checkin.uri
      assert reply.context == checkin.uri
    end

    test "broadcasts reply to checkin context topic when parent context was nil", %{
      scope: scope,
      checkin: checkin
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, remote_comment} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/nil-parent2",
          url: "https://remote.example.com/notes/nil-parent2",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Remote with nil context",
          in_reply_to_uri: checkin.uri,
          context: nil,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      Entries.subscribe_to_context(checkin.uri)

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          remote_comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      assert_receive {:note_created, received}
      assert received.id == reply.id
    end

    test "owner can create a reply with no max-length constraint applied", %{comment: comment} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end
      owner_person = People.set_person_role(person_fixture(), :owner) |> elem(1)
      owner_scope = Scope.for_person(owner_person)

      assert {:ok, reply} =
               Entries.Notes.create_reply(
                 owner_scope,
                 comment,
                 %{"content" => "owner reply", "published_tz" => "UTC"},
                 uri_fn,
                 uri_fn
               )

      assert reply.content == "owner reply"
    end

    test "replies to a checkin in the checkin's own thread", %{scope: scope, checkin: checkin} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      assert {:ok, reply} =
               Entries.Notes.create_reply(
                 scope,
                 checkin,
                 %{"content" => "On the checkin", "published_tz" => "UTC"},
                 uri_fn,
                 uri_fn
               )

      assert reply.in_reply_to_uri == checkin.uri
      assert reply.context == checkin.context
    end

    test "replies to a post in the post's own thread", %{scope: scope} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end
      post = post_fixture()

      assert {:ok, reply} =
               Entries.Notes.create_reply(
                 scope,
                 post,
                 %{"content" => "On the post", "published_tz" => "UTC"},
                 uri_fn,
                 uri_fn
               )

      assert reply.in_reply_to_uri == post.uri
      assert reply.context == post.context
    end

    test "allow_empty_content lets a reply to a note have no text", %{
      scope: scope,
      comment: comment
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      assert {:ok, reply} =
               Entries.Notes.create_reply(
                 scope,
                 comment,
                 %{"content" => "", "published_tz" => "UTC"},
                 uri_fn,
                 uri_fn,
                 allow_empty_content: true
               )

      assert reply.content in [nil, ""]
    end

    test "announce: false on a reply to a note skips the broadcast", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end
      Entries.subscribe_to_context(checkin.context)

      assert {:ok, _reply} =
               Entries.Notes.create_reply(
                 scope,
                 comment,
                 %{"content" => "Quiet", "published_tz" => "UTC"},
                 uri_fn,
                 uri_fn,
                 announce: false
               )

      refute_receive {:note_created, _}
    end
  end

  # A remote note with no thread of its own, as some servers send.
  defp stray_note(slug, in_reply_to) do
    {:ok, note} =
      Entries.Inbound.create_inbound_note(%{
        uri: "https://remote.example.com/notes/#{slug}",
        url: "https://remote.example.com/notes/#{slug}",
        author_uri: "https://remote.example.com/users/alice",
        content_html: slug,
        in_reply_to_uri: in_reply_to,
        context: nil,
        published_at_utc: ~U[2024-01-01 10:00:00Z]
      })

    note
  end

  describe "get_conversation/1" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      %{scope: scope, checkin: checkin}
    end

    test "returns empty list when no comments exist", %{checkin: checkin} do
      assert [] = Entries.Conversations.get_conversation(checkin)
    end

    test "returns a flat list of comments", %{scope: scope, checkin: checkin} do
      {:ok, c1} = create_comment(scope, checkin, %{"content" => "First", "published_tz" => "UTC"})

      {:ok, c2} =
        create_comment(scope, checkin, %{"content" => "Second", "published_tz" => "UTC"})

      tree = Entries.Conversations.get_conversation(checkin)
      assert length(tree) == 2

      ids = Enum.map(tree, & &1.id)
      assert c1.id in ids
      assert c2.id in ids
    end

    test "includes replies alongside their parent comment", %{scope: scope, checkin: checkin} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Top", "published_tz" => "UTC"})

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      tree = Entries.Conversations.get_conversation(checkin)
      ids = Enum.map(tree, & &1.id)
      assert comment.id in ids
      assert reply.id in ids
    end

    test "reply entries reference their parent via in_reply_to_uri", %{
      scope: scope,
      checkin: checkin
    } do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Top", "published_tz" => "UTC"})

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      tree = Entries.Conversations.get_conversation(checkin)
      loaded_reply = Enum.find(tree, &(&1.id == reply.id))
      assert loaded_reply.in_reply_to_uri == comment.uri
    end

    test "preloads author on all entries", %{scope: scope, checkin: checkin} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Top", "published_tz" => "UTC"})

      {:ok, _reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      tree = Entries.Conversations.get_conversation(checkin)
      Enum.each(tree, fn entry -> assert %Revix.People.Person{} = entry.author end)
    end

    test "preloads in_reply_to with author on replies", %{scope: scope, checkin: checkin} do
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Top", "published_tz" => "UTC"})

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "Reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      tree = Entries.Conversations.get_conversation(checkin)
      loaded_reply = Enum.find(tree, &(&1.id == reply.id))

      assert %Revix.Entries.Entry{} = loaded_reply.in_reply_to
      assert loaded_reply.in_reply_to.id == comment.id
      assert %Revix.People.Person{} = loaded_reply.in_reply_to.author
    end

    test "orders comments chronologically, oldest first", %{scope: scope, checkin: checkin} do
      t1 = ~U[2024-01-01 10:00:00Z]
      t2 = ~U[2024-01-01 11:00:00Z]

      {:ok, first} =
        create_comment(scope, checkin, %{"content" => "First", "published_tz" => "UTC"})

      {:ok, second} =
        create_comment(scope, checkin, %{"content" => "Second", "published_tz" => "UTC"})

      Revix.Repo.update!(Ecto.Changeset.change(first, published_at_utc: t1))
      Revix.Repo.update!(Ecto.Changeset.change(second, published_at_utc: t2))

      [c1, c2] = Entries.Conversations.get_conversation(checkin)
      assert c1.id == first.id
      assert c2.id == second.id
    end

    test "orders a full reply chain chronologically regardless of nesting depth", %{
      checkin: checkin
    } do
      {:ok, n1} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/order-1",
          url: "https://remote.example.com/notes/order-1",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Level 1",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, n2} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/order-2",
          url: "https://remote.example.com/notes/order-2",
          author_uri: "https://remote.example.com/users/bob",
          content_html: "Level 2",
          in_reply_to_uri: n1.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 11:00:00Z]
        })

      {:ok, n3} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/order-3",
          url: "https://remote.example.com/notes/order-3",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Level 3",
          in_reply_to_uri: n2.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 12:00:00Z]
        })

      tree = Entries.Conversations.get_conversation(checkin)
      ids = Enum.map(tree, & &1.id)
      assert ids == [n1.id, n2.id, n3.id]
    end

    test "includes remote top-level comments", %{checkin: checkin} do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/1",
          url: "https://remote.example.com/notes/1",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Remote hello",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      tree = Entries.Conversations.get_conversation(checkin)
      assert length(tree) == 1
      [comment] = tree
      assert comment.origin == :remote
      assert comment.author_uri == "https://remote.example.com/users/alice"
    end

    test "includes a remote reply to a local parent", %{scope: scope, checkin: checkin} do
      {:ok, parent} =
        create_comment(scope, checkin, %{"content" => "Local top", "published_tz" => "UTC"})

      {:ok, remote_reply} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/2",
          url: "https://remote.example.com/notes/2",
          author_uri: "https://remote.example.com/users/bob",
          content_html: "Remote reply",
          in_reply_to_uri: parent.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 11:00:00Z]
        })

      tree = Entries.Conversations.get_conversation(checkin)
      loaded_reply = Enum.find(tree, &(&1.id == remote_reply.id))
      assert loaded_reply.origin == :remote
      assert loaded_reply.in_reply_to_uri == parent.uri
    end

    test "author association is nil for remote comments with no local Person", %{checkin: checkin} do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/3",
          url: "https://remote.example.com/notes/3",
          author_uri: "https://remote.example.com/users/carol",
          content_html: "No local person",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 12:00:00Z]
        })

      [comment] = Entries.Conversations.get_conversation(checkin)
      assert is_nil(comment.author)
      assert comment.author_uri == "https://remote.example.com/users/carol"
    end

    test "includes remote comment with nil context when in_reply_to_uri matches checkin", %{
      checkin: checkin
    } do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/nil-ctx",
          url: "https://remote.example.com/notes/nil-ctx",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Nil context comment",
          in_reply_to_uri: checkin.uri,
          context: nil,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      tree = Entries.Conversations.get_conversation(checkin)
      assert length(tree) == 1
      [comment] = tree
      assert comment.content_html == "Nil context comment"
    end

    test "includes remote comment with foreign context when in_reply_to_uri matches checkin", %{
      checkin: checkin
    } do
      {:ok, _} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/foreign-ctx",
          url: "https://remote.example.com/notes/foreign-ctx",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Foreign context comment",
          in_reply_to_uri: checkin.uri,
          context: "https://mastodon.social/contexts/abc",
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      tree = Entries.Conversations.get_conversation(checkin)
      assert length(tree) == 1
      [comment] = tree
      assert comment.content_html == "Foreign context comment"
    end

    test "includes a remote reply-to-remote-reply", %{checkin: checkin} do
      {:ok, remote_parent} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/rp1",
          url: "https://remote.example.com/notes/rp1",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "Remote top-level",
          in_reply_to_uri: checkin.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 10:00:00Z]
        })

      {:ok, remote_reply} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/rp2",
          url: "https://remote.example.com/notes/rp2",
          author_uri: "https://remote.example.com/users/bob",
          content_html: "Remote reply to remote",
          in_reply_to_uri: remote_parent.uri,
          context: checkin.context,
          published_at_utc: ~U[2024-01-01 11:00:00Z]
        })

      tree = Entries.Conversations.get_conversation(checkin)
      ids = Enum.map(tree, & &1.id)
      assert ids == [remote_parent.id, remote_reply.id]
    end

    test "preloads entry_images on comments", %{scope: scope, checkin: checkin} do
      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "With image", "published_tz" => "UTC"})

      image = Revix.MediaFixtures.image_fixture(%{author_uri: scope.person.uri})
      Revix.MediaFixtures.entry_image_fixture(%{entry_id: comment.id, image_id: image.id})

      tree = Entries.Conversations.get_conversation(checkin)
      [loaded] = tree
      assert length(loaded.entry_images) == 1
      assert hd(loaded.entry_images).image_id == image.id
    end

    test "includes replies below a note filed outside the entry's thread", %{checkin: checkin} do
      stray = stray_note("stray", checkin.uri)
      below = stray_note("below", stray.uri)
      further = stray_note("further", below.uri)

      uris = checkin |> Entries.Conversations.get_conversation() |> Enum.map(& &1.uri)

      assert Enum.sort(uris) == Enum.sort([stray.uri, below.uri, further.uri])
    end

    test "preloads authors on replies found below the thread", %{checkin: checkin} do
      stray = stray_note("stray-a", checkin.uri)
      stray_note("below-a", stray.uri)

      notes = Entries.Conversations.get_conversation(checkin)

      assert length(notes) == 2
      refute Enum.any?(notes, &match?(%Ecto.Association.NotLoaded{}, &1.in_reply_to))
      refute Enum.any?(notes, &match?(%Ecto.Association.NotLoaded{}, &1.entry_images))
    end

    test "stops following replies after 50 levels", %{checkin: checkin} do
      leaf =
        Enum.reduce(1..52, checkin.uri, fn n, parent_uri ->
          stray_note("deep-#{n}", parent_uri).uri
        end)

      uris = checkin |> Entries.Conversations.get_conversation() |> Enum.map(& &1.uri)

      assert length(uris) == 51
      refute leaf in uris
    end

    test "leaves out notes whose replies never reach the entry", %{checkin: checkin} do
      top = stray_note("top", checkin.uri)
      stray_note("loop-a", "https://remote.example.com/notes/loop-b")
      stray_note("loop-b", "https://remote.example.com/notes/loop-a")

      assert [only] = Entries.Conversations.get_conversation(checkin)
      assert only.uri == top.uri
    end
  end

  describe "create_comment/5 PubSub broadcast" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      %{scope: scope, checkin: checkin}
    end

    test "broadcasts :note_created on context topic", %{scope: scope, checkin: checkin} do
      Entries.subscribe_to_context(checkin.context)

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Hello", "published_tz" => "UTC"})

      assert_receive {:note_created, received}
      assert received.id == comment.id
    end

    test "broadcasts :note_created on the feed topic", %{scope: scope, checkin: checkin} do
      Entries.subscribe_to_feed()

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Hello", "published_tz" => "UTC"})

      comment_id = comment.id
      assert_receive {:note_created, %{id: ^comment_id}}
    end
  end

  describe "update_comment/4 PubSub broadcast" do
    setup do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Original", "published_tz" => "UTC"})

      %{scope: scope, checkin: checkin, comment: comment}
    end

    test "broadcasts :note_updated on context topic", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      Entries.subscribe_to_context(checkin.context)

      {:ok, updated} = Entries.Notes.update_note(scope, comment, %{"content" => "Updated"})

      assert_receive {:note_updated, received}
      assert received.id == updated.id
    end
  end

  # ── Posts ────────────────────────────────────────────────────────────────────

  defp post_uri_fn(id), do: "https://example.com/posts/#{id}"

  defp post_url_fn(%{id: id, published_at_local: nil}), do: "https://example.com/posts/#{id}"

  defp post_url_fn(%{id: id, published_at_local: local, name: name}) do
    slug = Slug.slugify(name || "") |> then(fn s -> if s in [nil, ""], do: id, else: s end)
    year = Calendar.strftime(local, "%Y")
    month = Calendar.strftime(local, "%m")
    day = Calendar.strftime(local, "%d")
    "https://example.com/posts/#{id}/#{year}/#{month}/#{day}/#{slug}"
  end

  defp post_url_fn(%{id: id}), do: "https://example.com/posts/#{id}"

  describe "get_recent_posts/1" do
    test "returns local posts ordered most recently published first" do
      old = post_fixture(%{published_at_utc: ~U[2026-01-01 10:00:00Z]})
      new = post_fixture(%{published_at_utc: ~U[2026-01-15 10:00:00Z]})

      assert [first, second] = Entries.get_recent_posts()
      assert first.id == new.id
      assert second.id == old.id
    end

    test "excludes remote posts" do
      post_fixture(%{origin: :remote})
      assert [] = Entries.get_recent_posts()
    end

    test "excludes non-post entry types" do
      checkin_fixture()
      assert [] = Entries.get_recent_posts()
    end

    test "returns empty list when no posts exist" do
      assert [] = Entries.get_recent_posts()
    end

    test "respects the limit parameter" do
      for _ <- 1..5, do: post_fixture()
      assert length(Entries.get_recent_posts(3)) == 3
    end

    test "with :before opt excludes posts at or after the cursor" do
      old = post_fixture(%{published_at_utc: ~U[2026-01-01 10:00:00Z]})
      _new = post_fixture(%{published_at_utc: ~U[2026-01-15 10:00:00Z]})

      assert [post] = Entries.get_recent_posts(50, before: ~U[2026-01-15 10:00:00Z])
      assert post.id == old.id
    end
  end

  describe "get_local_post/1" do
    test "returns a post by id" do
      post = post_fixture()
      assert {:ok, found} = Entries.get_local_post(post.id)
      assert found.id == post.id
    end

    test "returns :not_found for unknown id" do
      assert {:error, :not_found} = Entries.get_local_post("11111111111")
    end

    test "returns :not_found for a checkin id" do
      checkin = checkin_fixture()
      assert {:error, :not_found} = Entries.get_local_post(checkin.id)
    end

    test "preloads author" do
      post = post_fixture()
      assert {:ok, found} = Entries.get_local_post(post.id)
      assert found.author != nil
    end

    test "returns :not_found for a malformed id" do
      assert {:error, :not_found} = Entries.get_local_post("not-valid-id")
    end
  end

  describe "create_local_post/4" do
    test "creates a post with required fields" do
      scope = person_scope_fixture()

      attrs = %{"published_tz" => "America/New_York", "content" => "Hello world"}

      assert {:ok, post} =
               Entries.create_local_post(scope, attrs, &post_uri_fn/1, &post_url_fn/1)

      assert post.type == :post
      assert post.origin == :local
      assert post.author_uri == scope.person.uri
      assert post.content == "Hello world"
      assert post.published_tz == "America/New_York"
      assert post.published_at_utc != nil
    end

    test "url includes YYYY/MM/DD and slug when published" do
      scope = person_scope_fixture()
      attrs = %{"published_tz" => "UTC", "name" => "Hello World"}

      assert {:ok, post} =
               Entries.create_local_post(scope, attrs, &post_uri_fn/1, &post_url_fn/1)

      year = Calendar.strftime(post.published_at_local, "%Y")
      month = Calendar.strftime(post.published_at_local, "%m")
      day = Calendar.strftime(post.published_at_local, "%d")

      assert post.url =~ "/posts/#{post.id}/#{year}/#{month}/#{day}/hello-world"
    end

    test "url uses id as slug when name is nil" do
      scope = person_scope_fixture()
      attrs = %{"published_tz" => "UTC"}

      assert {:ok, post} =
               Entries.create_local_post(scope, attrs, &post_uri_fn/1, &post_url_fn/1)

      year = Calendar.strftime(post.published_at_local, "%Y")
      month = Calendar.strftime(post.published_at_local, "%m")
      day = Calendar.strftime(post.published_at_local, "%d")

      assert post.url =~ "/posts/#{post.id}/#{year}/#{month}/#{day}/#{post.id}"
    end

    test "creates a post with an optional name" do
      scope = person_scope_fixture()
      attrs = %{"published_tz" => "UTC", "name" => "My Post Title"}

      assert {:ok, post} =
               Entries.create_local_post(scope, attrs, &post_uri_fn/1, &post_url_fn/1)

      assert post.name == "My Post Title"
    end

    test "converts content to HTML" do
      scope = person_scope_fixture()
      attrs = %{"published_tz" => "UTC", "content" => "**bold**"}

      assert {:ok, post} =
               Entries.create_local_post(scope, attrs, &post_uri_fn/1, &post_url_fn/1)

      assert post.content_html =~ "<strong>"
    end

    test "returns error when timezone is missing" do
      scope = person_scope_fixture()
      attrs = %{"content" => "No timezone"}

      assert {:error, changeset} =
               Entries.create_local_post(scope, attrs, &post_uri_fn/1, &post_url_fn/1)

      assert %{published_tz: [_ | _]} = errors_on(changeset)
    end

    test "returns error for invalid timezone" do
      scope = person_scope_fixture()
      attrs = %{"published_tz" => "Not/ATimezone"}

      assert {:error, changeset} =
               Entries.create_local_post(scope, attrs, &post_uri_fn/1, &post_url_fn/1)

      assert %{published_tz: [_ | _]} = errors_on(changeset)
    end
  end

  describe "get_local_posts_for_place/1" do
    test "returns posts associated with the place" do
      place = place_fixture()
      post = post_fixture()
      Revix.EntryPlaces.add_place(post.uri, place.uri)

      results = Entries.get_local_posts_for_place(place)
      assert length(results) == 1
      assert hd(results).id == post.id
    end

    test "returns empty list when no posts are associated" do
      place = place_fixture()
      assert [] = Entries.get_local_posts_for_place(place)
    end

    test "does not return posts associated with a different place" do
      place_a = place_fixture()
      place_b = place_fixture()
      post = post_fixture()
      Revix.EntryPlaces.add_place(post.uri, place_a.uri)

      assert [] = Entries.get_local_posts_for_place(place_b)
    end

    test "does not return checkins associated with the place" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      _ = checkin

      assert [] = Entries.get_local_posts_for_place(place)
    end

    test "orders posts by published_at_utc descending" do
      place = place_fixture()

      older =
        post_fixture(%{
          published_at_utc: ~U[2026-01-01 00:00:00Z],
          published_at_local: ~N[2026-01-01 00:00:00],
          published_tz: "UTC"
        })

      newer =
        post_fixture(%{
          published_at_utc: ~U[2026-06-01 00:00:00Z],
          published_at_local: ~N[2026-06-01 00:00:00],
          published_tz: "UTC"
        })

      Revix.EntryPlaces.add_place(older.uri, place.uri)
      Revix.EntryPlaces.add_place(newer.uri, place.uri)

      [first, second] = Entries.get_local_posts_for_place(place)
      assert first.id == newer.id
      assert second.id == older.id
    end
  end

  describe "create_local_post_with_companions/5" do
    test "creates post and companions atomically" do
      scope = person_scope_fixture()
      companion = person_fixture()
      attrs = %{"published_tz" => "UTC"}

      assert {:ok, post} =
               Entries.create_local_post_with_companions(
                 scope,
                 attrs,
                 &post_uri_fn/1,
                 &post_url_fn/1,
                 [companion.uri]
               )

      assert Revix.EntryPeople.companion_of?(companion.uri, post.uri)
    end

    test "rolls back if companion insert fails" do
      scope = person_scope_fixture()
      attrs = %{"published_tz" => "BAD/ZONE"}

      assert {:error, _} =
               Entries.create_local_post_with_companions(
                 scope,
                 attrs,
                 &post_uri_fn/1,
                 &post_url_fn/1,
                 []
               )

      assert [] = Entries.get_recent_posts()
    end
  end

  describe "companion rules on create" do
    defp companion_uris_of(entry),
      do: entry.uri |> Revix.EntryPeople.get_companions_for_entry() |> Enum.map(& &1.person_uri)

    test "a post keeps each companion once and never the author" do
      scope = person_scope_fixture()
      friend = person_fixture()

      assert {:ok, post} =
               Entries.create_local_post_with_companions(
                 scope,
                 %{"published_tz" => "UTC"},
                 &post_uri_fn/1,
                 &post_url_fn/1,
                 [friend.uri, scope.person.uri, friend.uri]
               )

      assert companion_uris_of(post) == [friend.uri]
    end

    test "a checkin keeps each companion once and never the author" do
      scope = person_scope_fixture()
      friend = person_fixture()

      assert {:ok, checkin} =
               Entries.create_local_checkin_with_companions(
                 scope,
                 place_fixture(),
                 %{
                   "starts_at_local" =>
                     NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute),
                   "starts_tz" => "Etc/UTC"
                 },
                 &checkin_uri/1,
                 &checkin_url/2,
                 [scope.person.uri, friend.uri, friend.uri]
               )

      assert companion_uris_of(checkin) == [friend.uri]
    end
  end

  describe "create_local_post_with_companions/6 — with place_uris" do
    test "creates post with places atomically" do
      scope = person_scope_fixture()
      place = place_fixture()
      attrs = %{"published_tz" => "UTC"}

      assert {:ok, post} =
               Entries.create_local_post_with_companions(
                 scope,
                 attrs,
                 &post_uri_fn/1,
                 &post_url_fn/1,
                 [],
                 [place.uri]
               )

      assert Revix.EntryPlaces.place_of?(place.uri, post.uri)
    end

    test "creates post with both companions and places" do
      scope = person_scope_fixture()
      companion = person_fixture()
      place = place_fixture()
      attrs = %{"published_tz" => "UTC"}

      assert {:ok, post} =
               Entries.create_local_post_with_companions(
                 scope,
                 attrs,
                 &post_uri_fn/1,
                 &post_url_fn/1,
                 [companion.uri],
                 [place.uri]
               )

      assert Revix.EntryPeople.companion_of?(companion.uri, post.uri)
      assert Revix.EntryPlaces.place_of?(place.uri, post.uri)
    end

    test "defaults to empty place_uris when omitted" do
      scope = person_scope_fixture()
      place = place_fixture()
      attrs = %{"published_tz" => "UTC"}

      assert {:ok, post} =
               Entries.create_local_post_with_companions(
                 scope,
                 attrs,
                 &post_uri_fn/1,
                 &post_url_fn/1,
                 []
               )

      refute Revix.EntryPlaces.place_of?(place.uri, post.uri)
    end
  end

  describe "update_local_post/4" do
    test "updates content" do
      post = post_fixture()

      assert {:ok, updated} =
               Entries.update_local_post(
                 post,
                 %{"content" => "New content"},
                 :user,
                 &post_url_fn/1
               )

      assert updated.content == "New content"
    end

    test "updates name" do
      post = post_fixture()

      assert {:ok, updated} =
               Entries.update_local_post(post, %{"name" => "New Title"}, :user, &post_url_fn/1)

      assert updated.name == "New Title"
    end

    test "name change updates url slug" do
      post =
        post_fixture(%{
          name: "Old Title",
          published_at_local: ~N[2026-03-15 10:00:00]
        })

      assert {:ok, updated} =
               Entries.update_local_post(post, %{"name" => "New Title"}, :user, &post_url_fn/1)

      assert updated.url =~ "/posts/#{post.id}/2026/03/15/new-title"
    end

    test "content-only change preserves the date and slug in url" do
      post = post_fixture(%{published_at_local: ~N[2026-03-15 10:00:00], name: "Same Title"})

      assert {:ok, first} =
               Entries.update_local_post(post, %{"content" => "First"}, :user, &post_url_fn/1)

      assert {:ok, second} =
               Entries.update_local_post(first, %{"content" => "Second"}, :user, &post_url_fn/1)

      assert second.url =~ "/posts/#{post.id}/2026/03/15/same-title"
      assert second.url == first.url
    end

    test "owner can update published_tz" do
      scope = person_scope_fixture()

      {:ok, post} =
        Entries.create_local_post(
          scope,
          %{"published_tz" => "UTC"},
          &post_uri_fn/1,
          &post_url_fn/1
        )

      People.set_person_role(scope.person, :owner)

      assert {:ok, updated} =
               Entries.update_local_post(
                 post,
                 %{"published_tz" => "America/Denver"},
                 :owner,
                 &post_url_fn/1
               )

      assert updated.published_tz == "America/Denver"
    end

    test "owner timezone change shifts date segment when date crosses midnight" do
      scope = person_scope_fixture()

      {:ok, post} =
        Entries.create_local_post(
          scope,
          %{"published_tz" => "UTC", "name" => "Midnight Post"},
          &post_uri_fn/1,
          &post_url_fn/1
        )

      People.set_person_role(scope.person, :owner)

      assert {:ok, updated} =
               Entries.update_local_post(
                 post,
                 %{"published_tz" => "America/Denver"},
                 :owner,
                 &post_url_fn/1
               )

      year = Calendar.strftime(updated.published_at_local, "%Y")
      month = Calendar.strftime(updated.published_at_local, "%m")
      day = Calendar.strftime(updated.published_at_local, "%d")

      assert updated.url =~ "/posts/#{post.id}/#{year}/#{month}/#{day}/midnight-post"
    end

    test "non-owner cannot update published_tz" do
      scope = person_scope_fixture()

      {:ok, post} =
        Entries.create_local_post(
          scope,
          %{"published_tz" => "UTC"},
          &post_uri_fn/1,
          &post_url_fn/1
        )

      {:ok, _} =
        Entries.update_local_post(
          post,
          %{"published_tz" => "America/Denver"},
          :user,
          &post_url_fn/1
        )

      {:ok, reloaded} = Entries.get_local_post(post.id)
      assert reloaded.published_tz == "UTC"
    end

    test "owner timezone change preserves published_at_utc" do
      scope = person_scope_fixture()

      {:ok, post} =
        Entries.create_local_post(
          scope,
          %{"published_tz" => "UTC"},
          &post_uri_fn/1,
          &post_url_fn/1
        )

      original_utc = post.published_at_utc
      People.set_person_role(scope.person, :owner)

      assert {:ok, updated} =
               Entries.update_local_post(
                 post,
                 %{"published_tz" => "America/Denver"},
                 :owner,
                 &post_url_fn/1
               )

      assert updated.published_at_utc == original_utc
      assert updated.published_tz == "America/Denver"

      expected_local =
        DateTime.shift_zone!(original_utc, "America/Denver") |> DateTime.to_naive()

      assert updated.published_at_local == expected_local
    end

    test "owner content update preserves published_at_utc" do
      scope = person_scope_fixture()

      {:ok, post} =
        Entries.create_local_post(
          scope,
          %{"published_tz" => "UTC"},
          &post_uri_fn/1,
          &post_url_fn/1
        )

      original_utc = post.published_at_utc
      People.set_person_role(scope.person, :owner)

      assert {:ok, updated} =
               Entries.update_local_post(
                 post,
                 %{"content" => "Updated content"},
                 :owner,
                 &post_url_fn/1
               )

      assert updated.published_at_utc == original_utc
    end

    test "sets modified_at_utc on successful update" do
      post = post_fixture()
      assert is_nil(post.modified_at_utc)

      assert {:ok, updated} =
               Entries.update_local_post(post, %{"content" => "Edited"}, :user, &post_url_fn/1)

      assert %DateTime{} = updated.modified_at_utc
    end
  end

  describe "change_post/2" do
    test "returns a changeset" do
      assert %Ecto.Changeset{} = Entries.change_post()
    end

    test "returns changeset without timezone validation (draft mode)" do
      cs = Entries.change_post(%{"published_tz" => "Bad/Zone"})
      assert %Ecto.Changeset{} = cs
    end
  end

  describe "get_recent_posts_for_person/2" do
    test "returns posts for the given person only" do
      scope_a = person_scope_fixture()
      scope_b = person_scope_fixture()
      post_fixture(%{author_uri: scope_a.person.uri})
      post_fixture(%{author_uri: scope_b.person.uri})

      results = Entries.get_recent_posts_for_person(scope_a.person)
      assert length(results) == 1
      assert hd(results).author_uri == scope_a.person.uri
    end

    test "respects the limit option" do
      scope = person_scope_fixture()
      for _ <- 1..5, do: post_fixture(%{author_uri: scope.person.uri})
      assert length(Entries.get_recent_posts_for_person(scope.person, 2)) == 2
    end
  end

  describe "inbound notes filed outside the entry's thread" do
    setup do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      stray = stray_note("ob-stray", checkin.uri)
      Entries.subscribe_to_context(checkin.context)
      %{checkin: checkin, stray: stray}
    end

    defp stray_attrs(slug, in_reply_to) do
      %{
        uri: "https://remote.example.com/notes/#{slug}",
        url: "https://remote.example.com/notes/#{slug}",
        author_uri: "https://remote.example.com/users/alice",
        content_html: slug,
        in_reply_to_uri: in_reply_to,
        context: nil,
        published_at_utc: ~U[2024-01-01 10:00:00Z]
      }
    end

    test "a new one is announced to the entry's thread", %{stray: stray} do
      attrs = stray_attrs("ob-new", stray.uri)

      {:ok, note} =
        Entries.Inbound.update_inbound_note(attrs.uri, attrs.author_uri, attrs)

      assert_receive {:note_created, %{id: id}}
      assert id == note.id
    end

    test "an edit is announced to the entry's thread", %{stray: stray} do
      attrs = stray_attrs("ob-edit", stray.uri)
      {:ok, note} = Entries.Inbound.create_inbound_note(attrs)

      Entries.Inbound.update_inbound_note(attrs.uri, attrs.author_uri, %{
        attrs
        | content_html: "edited"
      })

      assert_receive {:note_updated, %{id: id}}
      assert id == note.id
    end

    test "a delete is announced to the entry's thread", %{stray: stray} do
      attrs = stray_attrs("ob-del", stray.uri)
      {:ok, note} = Entries.Inbound.create_inbound_note(attrs)

      Entries.Inbound.delete_inbound_note(attrs.uri, attrs.author_uri)

      assert_receive {:note_deleted, id}
      assert id == note.id
    end

    test "one in the thread is announced there once", %{checkin: checkin} do
      attrs = %{stray_attrs("ob-in", checkin.uri) | context: checkin.context}

      Entries.Inbound.update_inbound_note(attrs.uri, attrs.author_uri, attrs)

      assert_receive {:note_created, _}
      refute_receive {:note_created, _}, 50
    end

    test "one whose root can't be found is announced only to its own thread" do
      attrs = %{
        stray_attrs("ob-lost", "https://elsewhere.example/x")
        | context: "https://elsewhere.example/ctx"
      }

      Entries.subscribe_to_context("https://elsewhere.example/ctx")

      Entries.Inbound.update_inbound_note(attrs.uri, attrs.author_uri, attrs)

      assert_receive {:note_created, _}
      refute_receive {:note_created, _}, 50
    end
  end

  describe "update_inbound_note/3" do
    @remote_note_uri "https://remote.example.com/notes/abc"
    @remote_actor_uri "https://remote.example.com/users/alice"

    defp note_attrs(uri \\ @remote_note_uri) do
      %{
        uri: uri,
        url: uri,
        author_uri: @remote_actor_uri,
        content_html: "<p>Hello</p>",
        published_at_utc: ~U[2026-05-14 10:00:00Z]
      }
    end

    test "updates an existing remote entry" do
      {:ok, existing} = Entries.Inbound.create_inbound_note(note_attrs())

      updated_attrs = Map.put(note_attrs(), :content_html, "<p>Updated</p>")

      assert {:ok, updated} =
               Entries.Inbound.update_inbound_note(
                 @remote_note_uri,
                 @remote_actor_uri,
                 updated_attrs
               )

      assert updated.id == existing.id
      assert updated.content_html == "<p>Updated</p>"
    end

    test "keeps the published time when the update has none" do
      {:ok, _existing} = Entries.Inbound.create_inbound_note(note_attrs())

      assert {:ok, updated} =
               Entries.Inbound.update_inbound_note(@remote_note_uri, @remote_actor_uri, %{
                 note_attrs()
                 | content_html: "<p>Updated</p>",
                   published_at_utc: nil
               })

      assert %{
               content_html: "<p>Updated</p>",
               published_at_utc: ~U[2026-05-14 10:00:00Z],
               published_at_local: ~N[2026-05-14 10:00:00],
               published_tz: "UTC"
             } = updated
    end

    test "creates the entry when not found (upsert path)" do
      assert {:ok, created} =
               Entries.Inbound.update_inbound_note(
                 @remote_note_uri,
                 @remote_actor_uri,
                 note_attrs()
               )

      assert created.uri == @remote_note_uri
      assert created.origin == :remote
    end

    test "returns {:error, :not_remote} when entry has local origin" do
      checkin = checkin_fixture()

      assert {:error, :not_remote} =
               Entries.Inbound.update_inbound_note(
                 checkin.uri,
                 @remote_actor_uri,
                 note_attrs(checkin.uri)
               )
    end

    test "returns {:error, :not_owner} when actor does not match entry author_uri" do
      {:ok, existing} = Entries.Inbound.create_inbound_note(note_attrs())

      updated_attrs = Map.put(note_attrs(), :content_html, "<p>Hijacked</p>")

      assert {:error, :not_owner} =
               Entries.Inbound.update_inbound_note(
                 @remote_note_uri,
                 "https://remote.example.com/users/mallory",
                 updated_attrs
               )

      assert Repo.get!(Entry, existing.id).content_html == "<p>Hello</p>"
    end
  end

  describe "delete_inbound_note/2" do
    @del_note_uri "https://remote.example.com/notes/del"
    @del_actor_uri "https://remote.example.com/users/alice"

    defp insert_remote_note do
      {:ok, entry} =
        Entries.Inbound.create_inbound_note(%{
          uri: @del_note_uri,
          url: @del_note_uri,
          author_uri: @del_actor_uri,
          content_html: "<p>Hi</p>",
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      entry
    end

    test "hard-deletes a remote entry when actor matches" do
      insert_remote_note()
      assert {:ok, _} = Entries.Inbound.delete_inbound_note(@del_note_uri, @del_actor_uri)
      assert is_nil(Repo.get_by(Entry, uri: @del_note_uri))
    end

    test "returns :ok when entry not found (idempotent)" do
      assert :ok = Entries.Inbound.delete_inbound_note(@del_note_uri, @del_actor_uri)
    end

    test "never deletes a local entry, even if the actor is its author" do
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin_fixture())

      assert :ok = Entries.Inbound.delete_inbound_note(comment.uri, scope.person.uri)
      assert Repo.get_by(Entry, uri: comment.uri)
    end

    test "returns :ok when actor does not match entry author_uri" do
      insert_remote_note()

      assert :ok =
               Entries.Inbound.delete_inbound_note(
                 @del_note_uri,
                 "https://remote.example.com/users/mallory"
               )

      assert Repo.get_by!(Entry, uri: @del_note_uri).origin == :remote
    end

    test "returns :ok for a local-origin entry" do
      checkin = checkin_fixture()
      assert :ok = Entries.Inbound.delete_inbound_note(checkin.uri, @del_actor_uri)
      assert Repo.get_by!(Entry, uri: checkin.uri).origin == :local
    end
  end

  describe "outbound delivery enqueueing" do
    test "create_local_checkin enqueues DeliverEntryWorker with Create" do
      scope = person_scope_fixture()
      place = place_fixture()

      {:ok, entry} =
        Entries.create_local_checkin(
          scope,
          place,
          %{"starts_at_local" => NaiveDateTime.utc_now(:second), "starts_tz" => "UTC"},
          &checkin_uri/1,
          &checkin_url/2
        )

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => entry.id, "activity_type" => "Create"}
      )
    end

    test "create_local_checkin skips delivery enqueue when disabled" do
      scope = person_scope_fixture()
      place = place_fixture()

      {:ok, _entry} =
        Entries.create_local_checkin(
          scope,
          place,
          %{"starts_at_local" => NaiveDateTime.utc_now(:second), "starts_tz" => "UTC"},
          &checkin_uri/1,
          &checkin_url/2,
          enqueue_delivery: false
        )

      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "create_local_post enqueues DeliverEntryWorker with Create" do
      scope = person_scope_fixture()

      {:ok, entry} =
        Entries.create_local_post(
          scope,
          %{"content" => "Hello!", "published_tz" => "UTC"},
          &post_uri_fn/1,
          &post_url_fn/1
        )

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => entry.id, "activity_type" => "Create"}
      )
    end

    test "create_local_post skips delivery enqueue when disabled" do
      scope = person_scope_fixture()

      {:ok, _entry} =
        Entries.create_local_post(
          scope,
          %{"content" => "Hello!", "published_tz" => "UTC"},
          &post_uri_fn/1,
          &post_url_fn/1,
          enqueue_delivery: false
        )

      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "publish_local_post announces the post on the feed" do
      draft = draft_post_fixture()
      id = draft.id
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")

      {:ok, _} =
        Entries.publish_local_post(draft, %{"published_tz" => "UTC"}, &post_url_fn/1)

      assert_receive {:post_created, %Entry{id: ^id}}
    end

    test "publish_local_post skips delivery enqueue when disabled" do
      scope = person_scope_fixture()

      {:ok, draft} =
        Entries.create_local_post(
          scope,
          %{"content" => "Draft"},
          &post_uri_fn/1,
          &post_url_fn/1,
          mode: :draft
        )

      {:ok, _published} =
        Entries.publish_local_post(
          draft,
          %{"content" => "Now published", "published_tz" => "UTC"},
          &post_url_fn/1,
          enqueue_delivery: false
        )

      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "create_comment enqueues DeliverEntryWorker with Create" do
      scope = person_scope_fixture()
      checkin = checkin_fixture()

      {:ok, entry} =
        create_comment(scope, checkin, %{"content" => "A comment.", "published_tz" => "UTC"})

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => entry.id, "activity_type" => "Create"}
      )
    end

    test "update_local_checkin enqueues DeliverEntryWorker with Update" do
      scope = person_scope_fixture()
      place = place_fixture()

      {:ok, entry} =
        Entries.create_local_checkin(
          scope,
          place,
          %{"starts_at_local" => NaiveDateTime.utc_now(:second), "starts_tz" => "UTC"},
          &checkin_uri/1,
          &checkin_url/2
        )

      {:ok, updated} = Entries.update_local_checkin(entry, %{"content" => "Updated"})

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => updated.id, "activity_type" => "Update"}
      )
    end

    test "update_local_checkin skips delivery enqueue when disabled" do
      checkin = checkin_fixture()

      {:ok, _updated} =
        Entries.update_local_checkin(checkin, %{"content" => "Updated"}, :user,
          enqueue_delivery: false
        )

      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "update_local_post enqueues DeliverEntryWorker with Update" do
      post = post_fixture()

      {:ok, updated} =
        Entries.update_local_post(post, %{"content" => "Updated"}, :user, &post_url_fn/1)

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => updated.id, "activity_type" => "Update"}
      )
    end

    test "update_local_post skips delivery enqueue when disabled" do
      post = post_fixture()

      {:ok, _updated} =
        Entries.update_local_post(post, %{"content" => "Updated"}, :user, &post_url_fn/1,
          enqueue_delivery: false
        )

      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "update_comment enqueues DeliverEntryWorker with Update" do
      scope = person_scope_fixture()
      checkin = checkin_fixture()

      {:ok, comment} =
        create_comment(scope, checkin, %{"content" => "Original", "published_tz" => "UTC"})

      {:ok, updated} = Entries.Notes.update_note(scope, comment, %{"content" => "Edited"})

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => updated.id, "activity_type" => "Update"}
      )
    end
  end

  # ── get_recent_notes_for_feed/2 ───────────────────────────────────────

  describe "get_recent_notes_for_feed/2" do
    test "returns notes on entries and notes replying to notes" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = comment_fixture(scope, checkin)

      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "A reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      ids =
        Entries.Notes.get_recent_notes_for_feed(50)
        |> Enum.map(& &1.id)

      assert comment.id in ids
      assert reply.id in ids
    end

    test "with :before opt excludes comments at or after the cursor" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      old = comment_fixture(scope, checkin, %{"content" => "Old"})

      :timer.sleep(1_100)
      _new = comment_fixture(scope, checkin, %{"content" => "New"})

      ids =
        Entries.Notes.get_recent_notes_for_feed(50, before: old.published_at_utc)
        |> Enum.map(& &1.id)

      assert ids == []
    end
  end

  # ── get_recent_notes_for_person_feed/2 ────────────────────────────────

  describe "get_recent_notes_for_person_feed/3" do
    test "includes replies authored by the person" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = comment_fixture(scope, checkin)

      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, reply} =
        Entries.Notes.create_reply(
          scope,
          comment,
          %{"content" => "A reply", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      ids =
        Entries.Notes.get_recent_notes_for_person_feed(scope.person, 50)
        |> Enum.map(& &1.id)

      assert comment.id in ids
      assert reply.id in ids
    end

    test "with :before opt excludes comments at or after the cursor" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      old = comment_fixture(scope, checkin, %{"content" => "Old"})

      :timer.sleep(1_100)
      _new = comment_fixture(scope, checkin, %{"content" => "New"})

      ids =
        Entries.Notes.get_recent_notes_for_person_feed(scope.person, 50,
          before: old.published_at_utc
        )
        |> Enum.map(& &1.id)

      assert ids == []
    end
  end

  # ── get_note_for_feed/1 ────────────────────────────────────────────────

  describe "get_note_for_feed/1" do
    test "returns {:ok, comment} with preloads for a valid note id" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = comment_fixture(scope, checkin)

      assert {:ok, found} = Entries.Notes.get_note_for_feed(comment.id)
      assert found.id == comment.id
      assert %Revix.Entries.Entry{} = found.in_reply_to
    end

    test "returns {:error, :not_found} for a nonexistent id" do
      nonexistent_id = Revix.Ecto.Base58Id.autogenerate()
      assert {:error, :not_found} = Entries.Notes.get_note_for_feed(nonexistent_id)
    end

    test "returns {:error, :not_found} when id belongs to a checkin (not a note)" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      assert {:error, :not_found} = Entries.Notes.get_note_for_feed(checkin.id)
    end

    test "returns {:error, :not_found} for a malformed id" do
      assert {:error, :not_found} = Entries.Notes.get_note_for_feed("not-valid-id")
    end
  end

  describe "post visibility" do
    defp accept_follow(follower, author) do
      {:ok, _follow} = Revix.Follows.follow(Scope.for_person(follower), author.uri)
    end

    test "can_view?/2 access matrix" do
      author = person_fixture()
      follower = person_fixture()
      other = person_fixture()
      accept_follow(follower, author)

      author_scope = Scope.for_person(author)
      follower_scope = Scope.for_person(follower)
      other_scope = Scope.for_person(other)

      matrix = [
        {:public, true, true, true, true},
        {:instance, false, true, true, true},
        {:followers, false, false, true, true},
        {:private, false, false, false, true}
      ]

      for {visibility, anonymous, other?, follower?, author?} <- matrix do
        post = post_fixture(%{author_uri: author.uri, visibility: visibility})

        assert Entries.can_view?(post, nil) == anonymous,
               "visibility #{visibility} anonymous"

        assert Entries.can_view?(post, other_scope) == other?,
               "visibility #{visibility} other user"

        assert Entries.can_view?(post, follower_scope) == follower?,
               "visibility #{visibility} follower"

        assert Entries.can_view?(post, author_scope) == author?,
               "visibility #{visibility} author"
      end
    end

    test "can_view?/2 shows a draft to its author alone, whatever its visibility" do
      author = person_scope_fixture()
      draft = draft_post_fixture(%{author_uri: author.person.uri, visibility: :public})

      assert Entries.can_view?(draft, author)
      refute Entries.can_view?(draft, person_scope_fixture())
      refute Entries.can_view?(draft, nil)
      assert Entries.can_view?(undated_remote_note_fixture(), nil)
    end

    test "can_view?/2 treats an unfollowed follower as a non-follower" do
      author = person_fixture()
      follower = person_fixture()
      follower_scope = Scope.for_person(follower)
      accept_follow(follower, author)
      post = post_fixture(%{author_uri: author.uri, visibility: :followers})
      assert Entries.can_view?(post, follower_scope)

      {:ok, _} = Revix.Follows.unfollow(follower_scope, author.uri)
      refute Entries.can_view?(post, follower_scope)
    end

    test "get_recent_posts/2 filters by scope" do
      author = person_fixture()
      follower = person_fixture()
      other = person_fixture()
      accept_follow(follower, author)

      public = post_fixture(%{author_uri: author.uri, visibility: :public})
      instance = post_fixture(%{author_uri: author.uri, visibility: :instance})
      followers = post_fixture(%{author_uri: author.uri, visibility: :followers})
      private = post_fixture(%{author_uri: author.uri, visibility: :private})

      ids = fn scope ->
        scope
        |> then(&Entries.get_recent_posts(50, scope: &1))
        |> Enum.map(& &1.id)
        |> Enum.sort()
      end

      assert ids.(nil) == [public.id]
      assert ids.(Scope.for_person(other)) == Enum.sort([public.id, instance.id])

      assert ids.(Scope.for_person(follower)) ==
               Enum.sort([public.id, instance.id, followers.id])

      assert ids.(Scope.for_person(author)) ==
               Enum.sort([public.id, instance.id, followers.id, private.id])
    end

    test "get_recent_posts_for_person/3 filters by scope" do
      author = person_fixture()
      follower = person_fixture()
      accept_follow(follower, author)

      public = post_fixture(%{author_uri: author.uri, visibility: :public})
      private = post_fixture(%{author_uri: author.uri, visibility: :private})

      public_id = public.id
      private_id = private.id

      assert [^public_id] =
               Enum.map(Entries.get_recent_posts_for_person(author, 50, scope: nil), & &1.id)

      assert [^public_id] =
               Enum.map(
                 Entries.get_recent_posts_for_person(author, 50,
                   scope: Scope.for_person(follower)
                 ),
                 & &1.id
               )

      assert Enum.sort(
               Enum.map(
                 Entries.get_recent_posts_for_person(author, 50, scope: Scope.for_person(author)),
                 & &1.id
               )
             ) == Enum.sort([public_id, private_id])
    end

    test "get_local_post/2 access matrix" do
      author = person_fixture()
      follower = person_fixture()
      other = person_fixture()
      accept_follow(follower, author)

      public = post_fixture(%{author_uri: author.uri, visibility: :public})
      instance = post_fixture(%{author_uri: author.uri, visibility: :instance})
      followers = post_fixture(%{author_uri: author.uri, visibility: :followers})
      private = post_fixture(%{author_uri: author.uri, visibility: :private})

      assert {:ok, _} = Entries.get_local_post(public.id)
      assert {:error, :not_found} = Entries.get_local_post(instance.id)
      assert {:ok, _} = Entries.get_local_post(instance.id, Scope.for_person(other))
      assert {:error, :not_found} = Entries.get_local_post(followers.id)
      assert {:error, :not_found} = Entries.get_local_post(followers.id, Scope.for_person(other))
      assert {:ok, _} = Entries.get_local_post(followers.id, Scope.for_person(follower))
      assert {:error, :not_found} = Entries.get_local_post(private.id)
      assert {:error, :not_found} = Entries.get_local_post(private.id, Scope.for_person(follower))
      assert {:ok, _} = Entries.get_local_post(private.id, Scope.for_person(author))
    end

    test "get_local_post/2 hides drafts from everyone but the author" do
      author = person_fixture()
      other = person_fixture()
      draft = draft_post_fixture(%{author_uri: author.uri})

      assert {:error, :not_found} = Entries.get_local_post(draft.id)
      assert {:error, :not_found} = Entries.get_local_post(draft.id, Scope.for_person(other))

      assert {:ok, found} = Entries.get_local_post(draft.id, Scope.for_person(author))
      assert found.id == draft.id
    end

    test "get_local_posts_for_place/2 filters by scope" do
      author = person_fixture()
      other = person_fixture()
      place = place_fixture()

      public = post_fixture(%{author_uri: author.uri, visibility: :public})
      private = post_fixture(%{author_uri: author.uri, visibility: :private})
      {:ok, _} = Revix.EntryPlaces.add_place(public.uri, place.uri)
      {:ok, _} = Revix.EntryPlaces.add_place(private.uri, place.uri)

      public_id = public.id
      private_id = private.id

      assert [^public_id] =
               place |> Entries.get_local_posts_for_place() |> Enum.map(& &1.id)

      assert [^public_id] =
               place
               |> Entries.get_local_posts_for_place(scope: Scope.for_person(other))
               |> Enum.map(& &1.id)

      assert Enum.sort(
               place
               |> Entries.get_local_posts_for_place(scope: Scope.for_person(author))
               |> Enum.map(& &1.id)
             ) == Enum.sort([public_id, private_id])
    end

    test "create_local_post stores the requested visibility" do
      scope = person_scope_fixture()

      {:ok, post} =
        Entries.create_local_post(
          scope,
          %{"content" => "hello", "published_tz" => "UTC", "visibility" => "followers"},
          &post_uri_fn/1,
          &post_url_fn/1,
          mode: :publish,
          enqueue_delivery: false
        )

      assert post.visibility == :followers
    end

    test "create_local_post defaults to public visibility" do
      scope = person_scope_fixture()

      {:ok, post} =
        Entries.create_local_post(
          scope,
          %{"content" => "hello", "published_tz" => "UTC"},
          &post_uri_fn/1,
          &post_url_fn/1,
          mode: :publish,
          enqueue_delivery: false
        )

      assert post.visibility == :public
    end

    test "create_local_post rejects an invalid visibility" do
      scope = person_scope_fixture()

      {:error, changeset} =
        Entries.create_local_post(
          scope,
          %{"content" => "hello", "published_tz" => "UTC", "visibility" => "everyone"},
          &post_uri_fn/1,
          &post_url_fn/1,
          mode: :publish,
          enqueue_delivery: false
        )

      assert %{visibility: [_ | _]} = errors_on(changeset)
    end

    test "enqueue_delivery is a no-op for private posts" do
      post = post_fixture(%{visibility: :private})

      assert :ok = Entries.enqueue_delivery(post, "Create")
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end

    test "enqueue_delivery enqueues for non-private posts" do
      post = post_fixture(%{visibility: :followers})

      assert :ok = Entries.enqueue_delivery(post, "Create")
      assert_enqueued(worker: Revix.Workers.DeliverEntryWorker, args: %{"entry_id" => post.id})
    end

    test "update_local_post keeps a published post's visibility" do
      post = post_fixture(%{visibility: :public})

      assert {:ok, updated} =
               Entries.update_local_post(
                 post,
                 %{"content" => "edited", "visibility" => "private"},
                 :user,
                 &post_url_fn/1,
                 enqueue_delivery: false
               )

      assert updated.visibility == :public
      assert updated.content == "edited"
    end

    test "update_local_checkin keeps a published checkin's visibility" do
      checkin = checkin_fixture(%{visibility: :public})

      assert {:ok, updated} =
               Entries.update_local_checkin(
                 checkin,
                 %{"content" => "edited", "visibility" => "private"},
                 :user,
                 enqueue_delivery: false
               )

      assert updated.visibility == :public
      assert updated.content == "edited"
    end

    test "update_local_checkin changes a draft checkin's visibility" do
      checkin =
        checkin_fixture(%{published_at_utc: nil, published_at_local: nil, published_tz: nil})

      assert {:ok, updated} =
               Entries.update_local_checkin(checkin, %{"visibility" => "followers"}, :user,
                 enqueue_delivery: false
               )

      assert updated.visibility == :followers
    end

    test "update_draft_post changes a draft post's visibility" do
      post = draft_post_fixture()

      assert {:ok, updated} = Entries.update_draft_post(post, %{"visibility" => "instance"})
      assert updated.visibility == :instance
    end

    test "a companion sees a non-public checkin they're on" do
      author = person_fixture()
      companion = person_fixture()
      checkin = checkin_fixture(%{author_uri: author.uri, visibility: :private})

      Repo.insert!(%Revix.EntryPeople.EntryPerson{
        entry_uri: checkin.uri,
        person_uri: companion.uri
      })

      companion_scope = Scope.for_person(companion)
      other_scope = person_scope_fixture()

      assert Entries.can_view?(checkin, companion_scope)
      refute Entries.can_view?(checkin, other_scope)

      assert checkin.id in Enum.map(
               Entries.get_recent_checkins(10, scope: companion_scope),
               & &1.id
             )

      refute checkin.id in Enum.map(Entries.get_recent_checkins(10, scope: other_scope), & &1.id)
    end

    test "visible_entries/2 keeps what the scope may see, in order" do
      author = person_fixture()
      follower = person_fixture()
      accept_follow(follower, author)

      public = post_fixture(%{author_uri: author.uri, visibility: :public})
      instance = post_fixture(%{author_uri: author.uri, visibility: :instance})
      followers = post_fixture(%{author_uri: author.uri, visibility: :followers})
      private = post_fixture(%{author_uri: author.uri, visibility: :private})
      all = [public, instance, followers, private]
      ids = &Enum.map(&1, fn e -> e.id end)

      assert ids.(Entries.visible_entries(all, nil)) == [public.id]

      assert ids.(Entries.visible_entries(all, person_scope_fixture())) == [
               public.id,
               instance.id
             ]

      assert ids.(Entries.visible_entries(all, Scope.for_person(follower))) ==
               [public.id, instance.id, followers.id]

      assert ids.(Entries.visible_entries(all, Scope.for_person(author))) == ids.(all)

      pending = person_fixture()
      {:ok, follow} = accept_follow(pending, author)
      follow |> Ecto.Changeset.change(accepted_at: nil) |> Repo.update!()

      assert ids.(Entries.visible_entries(all, Scope.for_person(pending))) == [
               public.id,
               instance.id
             ]
    end

    test "a reply whose conversation root is lost keeps its own visibility" do
      author = person_scope_fixture()
      post = post_fixture(%{author_uri: author.person.uri})
      reply = comment_fixture(author, post)
      Repo.delete!(post)

      reply = reply |> Ecto.Changeset.change(visibility: :followers) |> Repo.update!()
      assert Entries.Conversations.addressed_as_conversation(reply).visibility == :followers
    end
  end

  describe "checkin visibility" do
    defp checkin_with(visibility, author) do
      place = place_fixture()
      checkin_fixture(%{author_uri: author.uri, place_uri: place.uri, visibility: visibility})
    end

    test "get_recent_checkins/2 filters by scope" do
      author = person_fixture()
      follower = person_fixture()
      other = person_fixture()
      {:ok, _} = Revix.Follows.follow(Scope.for_person(follower), author.uri)

      public = checkin_with(:public, author)
      instance = checkin_with(:instance, author)
      followers = checkin_with(:followers, author)
      private = checkin_with(:private, author)

      ids = fn scope ->
        scope
        |> then(&Entries.get_recent_checkins(50, scope: &1))
        |> Enum.map(& &1.id)
        |> Enum.sort()
      end

      assert ids.(nil) == [public.id]
      assert ids.(Scope.for_person(other)) == Enum.sort([public.id, instance.id])

      assert ids.(Scope.for_person(follower)) ==
               Enum.sort([public.id, instance.id, followers.id])

      assert ids.(Scope.for_person(author)) ==
               Enum.sort([public.id, instance.id, followers.id, private.id])
    end

    test "get_local_checkin/2 access matrix" do
      author = person_fixture()
      follower = person_fixture()
      other = person_fixture()
      {:ok, _} = Revix.Follows.follow(Scope.for_person(follower), author.uri)

      public = checkin_with(:public, author)
      instance = checkin_with(:instance, author)
      followers = checkin_with(:followers, author)
      private = checkin_with(:private, author)

      assert {:ok, _} = Entries.get_local_checkin(public.id)
      assert {:error, :not_found} = Entries.get_local_checkin(instance.id)
      assert {:ok, _} = Entries.get_local_checkin(instance.id, Scope.for_person(other))
      assert {:error, :not_found} = Entries.get_local_checkin(followers.id)

      assert {:error, :not_found} =
               Entries.get_local_checkin(followers.id, Scope.for_person(other))

      assert {:ok, _} = Entries.get_local_checkin(followers.id, Scope.for_person(follower))
      assert {:error, :not_found} = Entries.get_local_checkin(private.id)

      assert {:error, :not_found} =
               Entries.get_local_checkin(private.id, Scope.for_person(follower))

      assert {:ok, _} = Entries.get_local_checkin(private.id, Scope.for_person(author))
    end

    test "get_local_checkins_for_place/2 filters by scope" do
      author = person_fixture()
      other = person_fixture()
      place = place_fixture()

      public =
        checkin_fixture(%{author_uri: author.uri, place_uri: place.uri, visibility: :public})

      private =
        checkin_fixture(%{author_uri: author.uri, place_uri: place.uri, visibility: :private})

      public_id = public.id
      private_id = private.id

      assert [^public_id] =
               place |> Entries.get_local_checkins_for_place() |> Enum.map(& &1.id)

      assert [^public_id] =
               place
               |> Entries.get_local_checkins_for_place(scope: Scope.for_person(other))
               |> Enum.map(& &1.id)

      assert Enum.sort(
               place
               |> Entries.get_local_checkins_for_place(scope: Scope.for_person(author))
               |> Enum.map(& &1.id)
             ) == Enum.sort([public_id, private_id])
    end

    test "create_local_checkin stores the requested visibility" do
      scope = person_scope_fixture()
      place = place_fixture()
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute)

      attrs = %{
        "starts_at_local" => recent,
        "starts_tz" => "Etc/UTC",
        "content" => "Secret spot",
        "visibility" => "private"
      }

      {:ok, checkin} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2,
          mode: :publish,
          enqueue_delivery: false
        )

      assert checkin.visibility == :private
    end

    test "enqueue_delivery is a no-op for private checkins" do
      checkin = checkin_with(:private, person_fixture())

      assert :ok = Entries.enqueue_delivery(checkin, "Create")
      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker)
    end
  end
end
