defmodule Revix.Entries.FetchedTest do
  use Revix.DataCase, async: true

  import Revix.PeopleFixtures

  alias Revix.Entries.Entry
  alias Revix.Entries.Fetched
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.Media.Image
  alias Revix.Places.Place
  alias Revix.Tags.EntryTag
  alias Revix.Tags.Tag

  @author "https://remote.example.com/users/alice"
  @now ~U[2026-12-10 12:00:00Z]
  @grace 168

  defp entry(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()
    at = ~U[2026-12-01 00:00:00Z]

    Repo.insert!(
      struct(
        %Entry{
          id: id,
          uri: "https://remote.example.com/notes/#{id}",
          url: "https://remote.example.com/notes/#{id}",
          type: :note,
          origin: :remote,
          author_uri: @author,
          fetched_at: ~U[2026-12-02 12:00:00Z],
          published_at_utc: at,
          published_at_local: DateTime.to_naive(at),
          published_tz: "UTC"
        },
        attrs
      )
    )
  end

  defp remote_place(slug) do
    {:ok, place} =
      Revix.Places.upsert_remote_place(%{
        uri: "https://remote.example.com/places/#{slug}",
        name: "Remote #{slug}",
        latitude: 40.0,
        longitude: -105.0
      })

    place
  end

  defp checkin_at(place_uri, attrs) do
    at = ~U[2026-12-01 00:00:00Z]

    attrs
    |> Map.merge(%{
      type: :checkin,
      place_uri: place_uri,
      starts_at_utc: at,
      starts_at_local: DateTime.to_naive(at),
      starts_tz: "UTC"
    })
    |> entry()
  end

  defp waypoint(place_uri) do
    Revix.TracesFixtures.trace_fixture()
    |> Revix.TracesFixtures.waypoint_fixture(%{place_uri: place_uri})
  end

  defp purge, do: Fetched.purge_unused(@grace, @now)
  defp exists?(%Entry{id: id}), do: Repo.get(Entry, id) != nil

  defp like(object_uri, author_uri, attrs \\ %{}) do
    Repo.insert!(
      struct(
        %Like{
          like_uri: "https://x.example/likes/#{System.unique_integer([:positive])}",
          author_uri: author_uri,
          object_uri: object_uri,
          origin: :local,
          published_at_utc: @now,
          published_at_local: DateTime.to_naive(@now),
          published_tz: "UTC"
        },
        attrs
      )
    )
  end

  defp follow(follower_uri, attrs) do
    Repo.insert!(
      struct(
        %Follow{
          uri: "https://x.example/follows/#{System.unique_integer([:positive])}",
          follower_uri: follower_uri,
          following_uri: @author,
          origin: :local,
          accepted_at: @now
        },
        attrs
      )
    )
  end

  describe "purge_unused/2" do
    test "deletes a fetched entry older than the grace period that nobody touched" do
      old = entry()
      assert {:ok, 1} = purge()
      refute exists?(old)
    end

    test "keeps a fetched entry still inside the grace period" do
      recent = entry(%{fetched_at: DateTime.add(@now, -@grace * 3600 + 60, :second)})
      assert {:ok, 0} = purge()
      assert exists?(recent)
    end

    test "deletes right at the end of the grace period" do
      edge = entry(%{fetched_at: DateTime.add(@now, -@grace * 3600 - 1, :second)})
      assert {:ok, 1} = purge()
      refute exists?(edge)
    end

    test "keeps delivered (unfetched) remote entries" do
      delivered = entry(%{fetched_at: nil})
      assert {:ok, 0} = purge()
      assert exists?(delivered)
    end

    test "keeps an entry with an active local like" do
      e = entry()
      like(e.uri, person_fixture().uri)
      assert {:ok, 0} = purge()
      assert exists?(e)
    end

    test "ignores remote and withdrawn likes" do
      e = entry()
      like(e.uri, "https://remote.example.com/users/bob", %{origin: :remote})
      like(e.uri, person_fixture().uri, %{unliked_at: @now})
      assert {:ok, 1} = purge()
    end

    test "deletes the purged entry's likes, leaving others alone" do
      purged = entry()
      kept = entry(%{fetched_at: nil})
      bob = "https://remote.example.com/users/bob"
      like(purged.uri, bob, %{origin: :remote})
      like(purged.uri, person_fixture().uri, %{unliked_at: @now})
      other = like(kept.uri, bob, %{origin: :remote})

      assert {:ok, 1} = purge()
      assert [%Like{id: id}] = Repo.all(Like)
      assert id == other.id
    end

    test "keeps an entry a local entry replies to" do
      e = entry()
      entry(%{origin: :local, fetched_at: nil, in_reply_to_uri: e.uri})
      assert {:ok, 0} = purge()
      assert exists?(e)
    end

    test "keeps an entry whose conversation has a local entry" do
      e = entry(%{context: "https://remote.example.com/contexts/1"})
      entry(%{origin: :local, fetched_at: nil, context: "https://remote.example.com/contexts/1"})
      assert {:ok, 0} = purge()
      assert exists?(e)
    end

    test "keeps a context-less entry whose thread has a local reply further down" do
      e = entry()
      mid = entry(%{fetched_at: nil, in_reply_to_uri: e.uri, context: e.uri})
      entry(%{origin: :local, fetched_at: nil, in_reply_to_uri: mid.uri, context: e.uri})
      assert {:ok, 0} = purge()
      assert exists?(e)
    end

    test "a remote reply does not keep it" do
      e = entry(%{context: "https://remote.example.com/contexts/2"})

      entry(%{
        fetched_at: nil,
        in_reply_to_uri: e.uri,
        context: "https://remote.example.com/contexts/2"
      })

      assert {:ok, 1} = purge()
      refute exists?(e)
    end

    test "keeps an entry with a companion" do
      e = entry()
      Repo.insert!(%EntryPerson{entry_uri: e.uri, person_uri: person_fixture().uri})
      assert {:ok, 0} = purge()
    end

    test "keeps an entry carrying a local tag but not a remote one" do
      tagged = entry()
      remote_tagged = entry()

      local_tag =
        Repo.insert!(%Tag{
          author_uri: person_fixture().uri,
          name: "Hike",
          slug: "hike",
          origin: :local
        })

      remote_tag =
        Repo.insert!(%Tag{author_uri: @author, name: "Walk", slug: "walk", origin: :remote})

      Repo.insert!(%EntryTag{entry_id: tagged.id, tag_id: local_tag.id})
      Repo.insert!(%EntryTag{entry_id: remote_tagged.id, tag_id: remote_tag.id})

      assert {:ok, 1} = purge()
      assert exists?(tagged)
      refute exists?(remote_tagged)
    end

    test "keeps an entry whose author a local person follows" do
      e = entry()
      follow(person_fixture().uri, %{})
      assert {:ok, 0} = purge()
      assert exists?(e)
    end

    test "pending, ended and remote follows do not keep it" do
      e = entry()
      follow(person_fixture().uri, %{accepted_at: nil})
      follow(person_fixture().uri, %{unfollowed_at: @now})
      follow("https://remote.example.com/users/bob", %{origin: :remote})
      assert {:ok, 1} = purge()
      refute exists?(e)
    end

    test "removes the purged entry's place links and orphaned images" do
      e = entry()

      Repo.insert!(%EntryPlace{
        entry_uri: e.uri,
        place_uri: "https://remote.example.com/places/1"
      })

      {:ok, image} =
        Revix.Media.create_image(%{
          file: %Plug.Upload{
            path: "test/support/fixtures/test.jpg",
            filename: "photo.jpg",
            content_type: "image/jpeg"
          },
          author_uri: @author,
          content_type: "image/jpeg"
        })

      {:ok, _} = Revix.Media.attach_image_to_entry(e.id, image.id, 0)

      assert {:ok, 1} = purge()
      refute Repo.get_by(EntryPlace, entry_uri: e.uri)
      refute Repo.get(Image, image.id)
    end

    test "removes remote places only the purged entries used" do
      checkin_place = remote_place("c")
      linked_place = remote_place("l")
      shared_place = remote_place("s")
      local_place = Revix.PlacesFixtures.place_fixture()

      checkin_at(checkin_place.uri, %{})
      e = entry()

      for place <- [linked_place, shared_place, local_place],
          do: Repo.insert!(%EntryPlace{entry_uri: e.uri, place_uri: place.uri})

      checkin_at(shared_place.uri, %{fetched_at: nil})

      assert {:ok, 2} = purge()
      refute Repo.get(Place, checkin_place.id)
      refute Repo.get(Place, linked_place.id)
      assert Repo.get(Place, shared_place.id)
      assert Repo.get(Place, local_place.id)
    end

    test "keeps a remote place a waypoint or a post's link still uses" do
      waypoint_place = remote_place("w")
      linked_place = remote_place("p")
      e = entry()

      for place <- [waypoint_place, linked_place],
          do: Repo.insert!(%EntryPlace{entry_uri: e.uri, place_uri: place.uri})

      kept = entry(%{fetched_at: nil})
      Repo.insert!(%EntryPlace{entry_uri: kept.uri, place_uri: linked_place.uri})
      waypoint(waypoint_place.uri)

      assert {:ok, 1} = purge()
      assert Repo.get(Place, waypoint_place.id)
      assert Repo.get(Place, linked_place.id)
    end

    test "announces the deletion to the entry's conversation" do
      e = entry(%{context: "https://remote.example.com/contexts/3"})
      Phoenix.PubSub.subscribe(Revix.PubSub, "context:https://remote.example.com/contexts/3")
      assert {:ok, 1} = purge()
      id = e.id
      assert_received {:note_deleted, ^id}
    end
  end
end
