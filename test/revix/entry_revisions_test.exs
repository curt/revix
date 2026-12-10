defmodule Revix.EntryRevisionsTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.TagsFixtures

  alias Revix.Entries
  alias Revix.EntryPeople
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.EntryRevisions
  alias Revix.EntryRevisions.EntryRevision
  alias Revix.Tags

  describe "snapshot/1" do
    test "captures text, times, place, places, tags and companions, lists sorted" do
      post =
        post_fixture(%{
          name: "Title",
          content: "Body",
          content_html: "<p>Body</p>",
          summary: "Sum",
          published_tz: "Europe/Paris",
          starts_at_local: ~N[2026-12-01 10:30:45],
          starts_tz: "Europe/Paris",
          starts_at_utc: ~U[2026-12-01 09:30:00Z],
          place_uri: "https://example.com/places/main"
        })

      [tag_b, tag_a] = Enum.sort_by([tag_fixture(), tag_fixture()], & &1.id, :desc)
      entry_tag_fixture(post, tag_b)
      entry_tag_fixture(post, tag_a)
      Repo.insert!(%EntryPlace{entry_uri: post.uri, place_uri: "https://x/places/b"})
      Repo.insert!(%EntryPlace{entry_uri: post.uri, place_uri: "https://x/places/a"})
      companion(post, "https://x/people/b")
      companion(post, "https://x/people/a")

      assert EntryRevisions.snapshot(post) == %{
               "name" => "Title",
               "content" => "Body",
               "content_html" => "<p>Body</p>",
               "summary" => "Sum",
               "published_tz" => "Europe/Paris",
               "starts_at_local" => "2026-12-01T10:30:00",
               "starts_tz" => "Europe/Paris",
               "place_uri" => "https://example.com/places/main",
               "places" => ["https://x/places/a", "https://x/places/b"],
               "tags" => [tag_a.id, tag_b.id],
               "companions" => ["https://x/people/a", "https://x/people/b"]
             }
    end
  end

  describe "record/1" do
    test "stores the first snapshot as revision 1" do
      post = post_fixture(%{content: "One"})

      assert {:ok, %EntryRevision{number: 1, snapshot: %{"content" => "One"}}} =
               EntryRevisions.record(post)
    end

    test "numbers later changes in order" do
      post = post_fixture(%{content: "One"})
      {:ok, _} = EntryRevisions.record(post)
      {:ok, post} = post |> Ecto.Changeset.change(content: "Two") |> Repo.update()

      assert {:ok, %EntryRevision{number: 2, snapshot: %{"content" => "Two"}}} =
               EntryRevisions.record(post)
    end

    test "skips a snapshot equal to the latest" do
      post = post_fixture()
      {:ok, _} = EntryRevisions.record(post)

      assert EntryRevisions.record(post) == :unchanged
      assert EntryRevisions.count(post) == 1
    end

    test "records an association change" do
      post = post_fixture()
      {:ok, _} = EntryRevisions.record(post)
      entry_tag_fixture(post, tag_fixture())

      assert {:ok, %EntryRevision{number: 2}} = EntryRevisions.record(post)
    end

    test "skips drafts" do
      draft = draft_post_fixture()

      assert EntryRevisions.record(draft) == :skipped
      assert EntryRevisions.count(draft) == 0
    end

    test "skips remote entries" do
      remote = post_fixture(%{origin: :remote})

      assert EntryRevisions.record(remote) == :skipped
    end

    test "skips comments" do
      scope = Revix.PeopleFixtures.person_scope_fixture()
      comment = comment_fixture(scope, checkin_fixture())

      assert EntryRevisions.record(comment) == :skipped
    end

    test "skips tombstoned entries" do
      gone = post_fixture(%{tombstoned_at: DateTime.utc_now(:second)})

      assert EntryRevisions.record(gone) == :skipped
    end
  end

  describe "record_uri/1" do
    test "records the entry with that uri" do
      post = post_fixture()

      assert {:ok, %EntryRevision{number: 1}} = EntryRevisions.record_uri(post.uri)
    end

    test "is :skipped for an unknown uri" do
      assert EntryRevisions.record_uri("https://example.com/posts/none") == :skipped
    end
  end

  describe "list/1 and count/1" do
    test "list is newest first and count is the total" do
      post = post_fixture(%{content: "One"})
      {:ok, _} = EntryRevisions.record(post)
      {:ok, post} = post |> Ecto.Changeset.change(content: "Two") |> Repo.update()
      {:ok, _} = EntryRevisions.record(post)

      assert [%{number: 2}, %{number: 1}] = EntryRevisions.list(post)
      assert EntryRevisions.count(post) == 2
      assert EntryRevisions.list(post_fixture()) == []
    end
  end

  describe "recorded by" do
    setup do
      scope = Revix.PeopleFixtures.person_scope_fixture()
      %{scope: scope, checkin: checkin_fixture(%{author_uri: scope.person.uri})}
    end

    test "Create and Update deliveries, not Delete", %{checkin: checkin} do
      Entries.enqueue_delivery(checkin, "Create")
      assert EntryRevisions.count(checkin) == 1

      Repo.insert!(%EntryPlace{entry_uri: checkin.uri, place_uri: "https://x/places/a"})
      Entries.enqueue_delivery(checkin, "Update")
      assert EntryRevisions.count(checkin) == 2

      Repo.insert!(%EntryPlace{entry_uri: checkin.uri, place_uri: "https://x/places/b"})
      Entries.enqueue_delivery(checkin, "Delete")
      assert EntryRevisions.count(checkin) == 2
    end

    test "a delivered update_local_checkin, not an undelivered one", %{checkin: checkin} do
      {:ok, checkin} =
        Entries.update_local_checkin(checkin, %{"content" => "Quiet"}, :user,
          enqueue_delivery: false
        )

      assert EntryRevisions.count(checkin) == 0

      {:ok, checkin} = Entries.update_local_checkin(checkin, %{"content" => "Loud"})
      assert [%{snapshot: %{"content" => "Loud"}}] = EntryRevisions.list(checkin)
    end

    test "retagging", %{scope: scope, checkin: checkin} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      entry_tag_fixture(checkin, tag)
      :ok = Tags.entry_retagged(checkin)

      assert [%{snapshot: %{"tags" => [id]}}] = EntryRevisions.list(checkin)
      assert id == tag.id
    end

    test "not renaming a tag", %{scope: scope, checkin: checkin} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      entry_tag_fixture(checkin, tag)
      {:ok, _} = EntryRevisions.record(checkin)
      {:ok, _} = Tags.update_tag(scope, tag, %{"name" => "Renamed"})

      assert EntryRevisions.count(checkin) == 1
    end

    test "adding and removing a companion", %{scope: scope, checkin: checkin} do
      friend = Revix.PeopleFixtures.person_fixture()
      {:ok, _} = EntryPeople.add_companion(scope, checkin.uri, friend.uri)
      assert [%{snapshot: %{"companions" => [uri]}}] = EntryRevisions.list(checkin)
      assert uri == friend.uri

      {:ok, _} = EntryPeople.remove_companion(scope, checkin.uri, friend.uri)
      assert [%{snapshot: %{"companions" => []}} | _] = EntryRevisions.list(checkin)
    end

    test "not a refused companion change", %{checkin: checkin} do
      stranger = Revix.PeopleFixtures.person_scope_fixture()
      friend = Revix.PeopleFixtures.person_fixture()
      {:error, :not_authorized} = EntryPeople.add_companion(stranger, checkin.uri, friend.uri)

      assert EntryRevisions.count(checkin) == 0
    end

    test "not a place that fails to save" do
      post = post_fixture()

      assert {:error, %Ecto.Changeset{}} = EntryPlaces.add_place(post.uri, "")
      assert EntryRevisions.count(post) == 0
    end

    test "adding and removing a place" do
      post = post_fixture()
      {:ok, _} = EntryPlaces.add_place(post.uri, "https://x/places/a")
      assert [%{snapshot: %{"places" => ["https://x/places/a"]}}] = EntryRevisions.list(post)

      {:ok, _} = EntryPlaces.remove_place(post.uri, "https://x/places/a")
      assert [%{snapshot: %{"places" => []}} | _] = EntryRevisions.list(post)
    end
  end

  describe "history/1" do
    test "lists revisions newest first with names and what changed" do
      person = Revix.PeopleFixtures.person_fixture()
      place = Revix.PlacesFixtures.place_fixture()
      tag = tag_fixture()
      post = post_fixture(%{name: "A", content: "One"})
      {:ok, _} = EntryRevisions.record(post)

      entry_tag_fixture(post, tag)
      Repo.insert!(%EntryPlace{entry_uri: post.uri, place_uri: place.uri})
      companion(post, person.uri)
      {:ok, post} = post |> Ecto.Changeset.change(content: "Two") |> Repo.update()
      {:ok, _} = EntryRevisions.record(post)

      {:ok, post} =
        post |> Ecto.Changeset.change(name: "B", published_tz: "Europe/Paris") |> Repo.update()

      {:ok, _} = EntryRevisions.record(post)

      assert [third, second, first] = EntryRevisions.history(post)

      assert %{number: 3, changes: [:name, :time], snapshot: %{"name" => "B"}} = third
      assert %{number: 2, changes: [:content, :places, :tags, :companions]} = second
      assert [%{id: tag_id}] = second.tags
      assert tag_id == tag.id
      assert [%{id: place_id}] = second.places
      assert place_id == place.id
      assert [%{id: person_id}] = second.companions
      assert person_id == person.id
      assert %{number: 1, changes: [], tags: [], places: [], companions: []} = first
      assert %DateTime{} = first.inserted_at
    end

    test "resolves a checkin's place and drops deleted tags" do
      place = Revix.PlacesFixtures.place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      tag = tag_fixture()
      entry_tag_fixture(checkin, tag)
      {:ok, _} = EntryRevisions.record(checkin)
      Repo.delete!(tag)

      {:ok, checkin} =
        checkin |> Ecto.Changeset.change(place_uri: "https://x/places/gone") |> Repo.update()

      {:ok, _} = EntryRevisions.record(checkin)

      assert [%{changes: [:place, :tags], place: nil}, %{place: %{id: id}, tags: []}] =
               EntryRevisions.history(checkin)

      assert id == place.id
    end
  end

  test "history/1 orders a revision's tags by name" do
    post = post_fixture()

    [first_id, second_id] =
      Enum.sort([Revix.Ecto.Base58Id.autogenerate(), Revix.Ecto.Base58Id.autogenerate()])

    entry_tag_fixture(post, tag_fixture(%{id: first_id, name: "zebra"}))
    entry_tag_fixture(post, tag_fixture(%{id: second_id, name: "aardvark"}))
    {:ok, _} = EntryRevisions.record(post)

    assert [%{tags: [%{name: "aardvark"}, %{name: "zebra"}]}] = EntryRevisions.history(post)
  end

  describe "edited_at/1" do
    test "is the latest revision's time once there are two, else nil" do
      post = post_fixture(%{content: "One"})
      assert EntryRevisions.edited_at(post) == nil

      {:ok, _} = EntryRevisions.record(post)
      assert EntryRevisions.edited_at(post) == nil

      {:ok, post} = post |> Ecto.Changeset.change(content: "Two") |> Repo.update()
      {:ok, second} = EntryRevisions.record(post)
      assert EntryRevisions.edited_at(post) == second.inserted_at
    end
  end

  test "revisions go when the entry is deleted" do
    post = post_fixture()
    {:ok, _} = EntryRevisions.record(post)
    Repo.delete!(post)

    assert Repo.aggregate(EntryRevision, :count) == 0
  end

  defp companion(entry, person_uri) do
    Repo.insert!(%EntryPerson{
      entry_uri: entry.uri,
      person_uri: person_uri,
      type: :companion,
      origin: :local
    })
  end
end
