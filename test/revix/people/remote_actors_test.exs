defmodule Revix.People.RemoteActorsTest do
  use Revix.DataCase, async: true

  import Revix.PeopleFixtures

  alias Revix.People.{Person, RemoteActors}

  describe "delete_remote_person/1" do
    @remote_uri "https://remote.example.com/users/alice"

    defp insert_remote_person do
      {:ok, person} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: @remote_uri,
          public_key: "fake-key",
          username: "alice",
          display_name: "Alice"
        })

      person
    end

    test "deletes the person record and returns :ok" do
      person = insert_remote_person()

      assert :ok = RemoteActors.delete_remote_person(person)
      assert is_nil(Revix.Repo.get_by(Person, uri: @remote_uri))
    end

    test "cascades to entries authored by the person" do
      person = insert_remote_person()

      {:ok, entry} =
        Revix.Entries.Inbound.create_inbound_note(%{
          uri: "#{@remote_uri}/notes/1",
          url: "#{@remote_uri}/notes/1",
          author_uri: @remote_uri,
          content_html: "<p>Hi</p>",
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      assert :ok = RemoteActors.delete_remote_person(person)
      assert is_nil(Revix.Repo.get_by(Revix.Entries.Entry, id: entry.id))
    end

    test "cascades to likes authored by the person" do
      person = insert_remote_person()

      Revix.Likes.Inbound.upsert_like(%{
        author_uri: @remote_uri,
        object_uri: "https://example.com/entries/abc",
        like_uri: "#{@remote_uri}/likes/1"
      })

      assert :ok = RemoteActors.delete_remote_person(person)
      refute Revix.Repo.exists?(from l in Revix.Likes.Like, where: l.author_uri == ^@remote_uri)
    end

    test "cascades to follows where person is follower" do
      person = insert_remote_person()

      Revix.Follows.upsert_inbound_follow(%{
        uri: "#{@remote_uri}/follows/1",
        follower_uri: @remote_uri,
        following_uri: "https://local.example.com/people/1"
      })

      assert :ok = RemoteActors.delete_remote_person(person)

      refute Revix.Repo.exists?(
               from f in Revix.Follows.Follow, where: f.follower_uri == ^@remote_uri
             )
    end

    test "cascades to follows where person is being followed" do
      person = insert_remote_person()
      local = person_fixture()

      Revix.Follows.upsert_inbound_follow(%{
        uri: "#{local.uri}/follows/1",
        follower_uri: local.uri,
        following_uri: @remote_uri
      })

      assert :ok = RemoteActors.delete_remote_person(person)

      refute Revix.Repo.exists?(
               from f in Revix.Follows.Follow, where: f.following_uri == ^@remote_uri
             )
    end

    test "cascades to entry_people rows for the person" do
      person = insert_remote_person()
      local = person_fixture()
      checkin = Revix.EntriesFixtures.checkin_fixture(%{author_uri: local.uri})

      Revix.Repo.insert!(%Revix.EntryPeople.EntryPerson{
        id: Revix.Ecto.Base58Id.autogenerate(),
        entry_uri: checkin.uri,
        person_uri: @remote_uri,
        type: :companion,
        origin: :remote
      })

      assert :ok = RemoteActors.delete_remote_person(person)

      refute Revix.Repo.exists?(
               from ep in Revix.EntryPeople.EntryPerson, where: ep.person_uri == ^@remote_uri
             )
    end

    test "returns {:error, :local_person} for a local person" do
      local = person_fixture()
      assert {:error, :local_person} = RemoteActors.delete_remote_person(local)
      assert Revix.Repo.get_by(Person, id: local.id)
    end
  end

  describe "remote_actor_uris/1" do
    test "returns the remote actor URIs that contain the term, from every source" do
      {:ok, _} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: "https://Blocked.test/users/p",
          public_key: "k",
          username: "p"
        })

      Revix.Likes.Inbound.upsert_like(%{
        author_uri: "https://a.blocked.test/users/l",
        object_uri: "https://example.com/entries/abc",
        like_uri: "https://a.blocked.test/likes/1"
      })

      Revix.Likes.Inbound.upsert_like(%{
        author_uri: "https://ok.test/users/l",
        object_uri: "https://example.com/entries/abc",
        like_uri: "https://ok.test/likes/1"
      })

      assert Enum.sort(RemoteActors.remote_actor_uris("blocked.test")) ==
               ["https://Blocked.test/users/p", "https://a.blocked.test/users/l"]
    end

    test "treats LIKE wildcards in the term literally" do
      Revix.Likes.Inbound.upsert_like(%{
        author_uri: "https://ok.test/users/l",
        object_uri: "https://example.com/entries/abc",
        like_uri: "https://ok.test/likes/1"
      })

      assert RemoteActors.remote_actor_uris("%") == []
      assert RemoteActors.remote_actor_uris("ok_test") == []
    end
  end

  describe "purge_remote_actor/1" do
    @purge_uri "https://blocked.test/users/eve"

    defp remote_note(uri, n, attrs \\ %{}) do
      {:ok, entry} =
        Revix.Entries.Inbound.create_inbound_note(
          Map.merge(
            %{
              uri: "#{uri}/notes/#{n}",
              url: "#{uri}/notes/#{n}",
              author_uri: uri,
              content_html: "<p>Hi</p>",
              published_at_utc: ~U[2026-05-14 10:00:00Z]
            },
            attrs
          )
        )

      entry
    end

    test "purges an actor's data even when no person record exists" do
      entry = remote_note(@purge_uri, 1)

      Revix.Likes.Inbound.upsert_like(%{
        author_uri: @purge_uri,
        object_uri: "https://example.com/entries/abc",
        like_uri: "#{@purge_uri}/likes/1"
      })

      assert :ok = RemoteActors.purge_remote_actor(@purge_uri)
      refute Revix.Repo.get(Revix.Entries.Entry, entry.id)
      refute Revix.Repo.exists?(from l in Revix.Likes.Like, where: l.author_uri == ^@purge_uri)
    end

    test "deletes the person record when there is one" do
      {:ok, _} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: @purge_uri,
          public_key: "fake-key",
          username: "eve",
          display_name: "Eve"
        })

      assert :ok = RemoteActors.purge_remote_actor(@purge_uri)
      assert is_nil(Revix.Repo.get_by(Person, uri: @purge_uri))
    end

    test "deletes the images the actor sent" do
      entry = remote_note(@purge_uri, 1)
      image = Revix.MediaFixtures.image_fixture(%{author_uri: @purge_uri})

      Revix.MediaFixtures.entry_image_fixture(%{
        entry_id: entry.id,
        image_id: image.id,
        position: 0
      })

      other = Revix.MediaFixtures.image_fixture(%{author_uri: "https://ok.test/users/a"})

      assert :ok = RemoteActors.purge_remote_actor(@purge_uri)
      refute Revix.Repo.get(Revix.Media.Image, image.id)
      assert Revix.Repo.get(Revix.Media.Image, other.id)
    end

    test "tells open conversations that each purged note is gone" do
      context = "https://example.com/contexts/1"
      entry = remote_note(@purge_uri, 1, %{context: context})
      Revix.Entries.subscribe_to_context(context)

      assert :ok = RemoteActors.purge_remote_actor(@purge_uri)
      entry_id = entry.id
      assert_receive {:note_deleted, ^entry_id}
    end

    test "leaves other actors' data alone" do
      kept = remote_note("https://ok.test/users/a", 1)

      assert :ok = RemoteActors.purge_remote_actor(@purge_uri)
      assert Revix.Repo.get(Revix.Entries.Entry, kept.id)
    end

    test "refuses a local person" do
      local = person_fixture()
      assert {:error, :local_person} = RemoteActors.purge_remote_actor(local.uri)
      assert Revix.Repo.get_by(Person, id: local.id)
    end
  end
end
