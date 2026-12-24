defmodule Revix.AppEntriesTest do
  use Revix.DataCase, async: true

  import Revix.AppAuthFixtures
  import Revix.EntriesFixtures
  import Revix.MediaFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.AppAuth.Grant
  alias Revix.AppEntries
  alias Revix.Entries.Entry
  alias Revix.Media
  alias Revix.Media.Image
  alias Revix.People
  alias Revix.People.Scope
  alias Revix.Tags
  alias Revix.Workers.DeliverEntryWorker

  def checkin_uri(id), do: "https://revix.test/checkins/#{id}"
  def checkin_url(id, slug), do: "https://revix.test/checkins/#{id}/#{slug}"
  def post_uri(id), do: "https://revix.test/posts/#{id}"
  def post_url(post), do: "https://revix.test/posts/#{post.id}"
  def tag_uri(id), do: "https://revix.test/tags/#{id}"

  @now ~U[2026-12-01 12:00:00Z]
  @urls %{
    checkin_uri: &__MODULE__.checkin_uri/1,
    checkin_url: &__MODULE__.checkin_url/2,
    post_uri: &__MODULE__.post_uri/1,
    post_url: &__MODULE__.post_url/1,
    tag_uri: &__MODULE__.tag_uri/1
  }

  defp contributor_scope, do: scope_with_role(:contributor)
  defp owner_scope, do: scope_with_role(:owner)

  defp scope_with_role(role) do
    {:ok, person} = People.set_person_role(person_fixture(), role)
    Scope.for_person(person)
  end

  # An hour ago in Denver, within any role's backdating window.
  defp denver_hour_ago do
    "America/Denver"
    |> DateTime.now!()
    |> DateTime.add(-1, :hour)
    |> DateTime.to_naive()
    |> NaiveDateTime.truncate(:second)
  end

  defp checkin_attrs(attrs) do
    Map.merge(
      %{
        "place_id" => place_fixture().id,
        "content" => "Coffee",
        "starts_at_local" => NaiveDateTime.to_iso8601(denver_hour_ago()),
        "starts_tz" => "America/Denver"
      },
      attrs
    )
  end

  defp image_ids(entry), do: entry.id |> Media.get_images_for_entry() |> Enum.map(& &1.id)

  defp tag_names(entry), do: entry |> Tags.list_tags_for_entry() |> Enum.map(& &1.name)

  defp companion_uris(entry),
    do: entry.uri |> Revix.EntryPeople.get_companions_for_entry() |> Enum.map(& &1.person_uri)

  defp create_checkin(scope, attrs \\ %{}, opts \\ []),
    do: AppEntries.create_checkin(scope, checkin_attrs(attrs), @urls, opts)

  defp sign_in(scope) do
    %{access_token: token} = grant_fixture(scope)
    Repo.get_by!(Grant, access_token_hash: :crypto.hash(:sha256, token))
  end

  defp entry_count, do: Repo.aggregate(Entry, :count)

  defp creates do
    length(all_enqueued(worker: DeliverEntryWorker, args: %{"activity_type" => "Create"}))
  end

  describe "create_checkin/3" do
    test "saves a draft at the place with its photos, tags and companions" do
      scope = contributor_scope()
      place = place_fixture()
      [first, second] = for _ <- 1..2, do: image_fixture(%{author_uri: scope.person.uri})
      friend = person_fixture()

      assert {:ok, %Entry{published_at_utc: nil} = checkin} =
               create_checkin(scope, %{
                 "place_id" => place.id,
                 "image_ids" => [second.id, first.id],
                 "tags" => ["Coffee", "Mornings"],
                 "companion_uris" => [friend.uri]
               })

      assert checkin.place_uri == place.uri
      assert checkin.content == "Coffee"
      assert NaiveDateTime.diff(denver_hour_ago(), checkin.starts_at_local) in 0..5
      assert checkin.starts_tz == "America/Denver"
      assert checkin.uri == "https://revix.test/checkins/#{checkin.id}"
      assert image_ids(checkin) == [second.id, first.id]
      assert Enum.sort(tag_names(checkin)) == ["Coffee", "Mornings"]
      assert companion_uris(checkin) == [friend.uri]
      assert checkin.place.id == place.id
      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "publishes when asked, delivering a Create" do
      scope = person_scope_fixture()

      assert {:ok, %Entry{published_at_utc: %DateTime{}} = checkin} =
               create_checkin(scope, %{"publish" => true})

      assert_enqueued(
        worker: DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Create"}
      )
    end

    test "ignores fields the app may not set" do
      scope = person_scope_fixture()

      {:ok, checkin} = create_checkin(scope, %{"author_uri" => "https://evil.test/me"})

      assert checkin.author_uri == scope.person.uri
    end

    test "needs a local place" do
      scope = person_scope_fixture()

      assert {:error, {:missing, :place, "nope"}} =
               create_checkin(scope, %{"place_id" => "nope"})

      assert Repo.aggregate(Entry, :count) == 0
    end

    test "takes only the person's own images" do
      scope = person_scope_fixture()
      theirs = image_fixture()

      assert {:error, {:missing, :image, id}} =
               create_checkin(scope, %{"image_ids" => [theirs.id]})

      assert id == theirs.id
      assert Repo.aggregate(Entry, :count) == 0
    end

    test "takes only people it knows as companions" do
      scope = person_scope_fixture()
      uri = "https://nowhere.test/people/x"

      assert {:error, {:missing, :person, ^uri}} =
               create_checkin(scope, %{"companion_uris" => [uri]})

      assert Repo.aggregate(Entry, :count) == 0
    end

    test "only a true publish publishes" do
      assert {:ok, %Entry{published_at_utc: nil}} =
               create_checkin(person_scope_fixture(), %{"publish" => "true"})
    end

    test "takes up to 64 companions" do
      uris = for i <- 1..64, do: "https://x.test/people/#{i}"

      assert {:error, {:missing, :person, "https://x.test/people/1"}} =
               create_checkin(person_scope_fixture(), %{"companion_uris" => uris})
    end

    test "places photos from position 0" do
      scope = person_scope_fixture()
      image = image_fixture(%{author_uri: scope.person.uri})
      {:ok, checkin} = create_checkin(scope, %{"image_ids" => [image.id]})

      assert [%{position: 0}] =
               Repo.all(Revix.Media.EntryImage) |> Enum.filter(&(&1.entry_id == checkin.id))
    end

    test "needs companions as a list of URIs" do
      scope = person_scope_fixture()

      assert {:error, {:invalid_ids, :companion_uris}} =
               create_checkin(scope, %{"companion_uris" => "https://x.test"})

      assert {:error, {:invalid_ids, :companion_uris}} =
               create_checkin(scope, %{"companion_uris" => [1]})

      assert {:error, {:invalid_ids, :companion_uris}} =
               create_checkin(scope, %{"companion_uris" => [scope.person.uri, 1]})
    end

    test "limits companions" do
      scope = person_scope_fixture()
      uris = for i <- 0..64, do: "https://x.test/people/#{i}"

      assert {:error, {:too_many_ids, :companion_uris, 64}} =
               create_checkin(scope, %{"companion_uris" => uris})
    end

    test "tags need a contributor" do
      scope = person_scope_fixture()

      assert {:error, :forbidden} =
               create_checkin(scope, %{"tags" => ["Coffee"], "publish" => true})

      assert Repo.aggregate(Entry, :count) == 0
      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "an empty tag list needs no contributor" do
      assert {:ok, _checkin} = create_checkin(person_scope_fixture(), %{"tags" => []})
    end

    test "rejects unusable tag names" do
      assert {:error, :invalid_tags} = create_checkin(contributor_scope(), %{"tags" => [" "]})
    end

    test "returns the changeset for invalid fields" do
      scope = person_scope_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               create_checkin(scope, %{"starts_tz" => "Mars/Olympus"})

      assert errors_on(changeset)[:starts_tz]
    end
  end

  describe "check-ins with unusable fields" do
    test "are refused on create" do
      for {attrs, field} <- [
            {%{"content" => "a\0b"}, :content},
            {%{"visibility" => nil}, :visibility}
          ],
          publish <- [false, true] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 create_checkin(person_scope_fixture(), Map.put(attrs, "publish", publish))

        assert [{^field, [_]}] = Map.to_list(errors_on(changeset))
      end
    end

    test "are refused on edit" do
      scope = owner_scope()
      {:ok, checkin} = create_checkin(scope)

      for {field, value} <- [
            content: "a\0b",
            visibility: nil,
            starts_at_local: nil,
            starts_tz: nil
          ] do
        attrs = %{to_string(field) => value}
        assert {:error, changeset} = AppEntries.update_checkin(scope, checkin.id, attrs, @urls)
        assert [{^field, [_]}] = Map.to_list(errors_on(changeset))
      end
    end

    test "are refused for a companion URI Postgres can't store" do
      assert create_checkin(person_scope_fixture(), %{"companion_uris" => ["https://a\0"]}) ==
               {:error, {:invalid_ids, :companion_uris}}
    end
  end

  describe "create_post/3" do
    test "saves a draft with places, photos, tags and companions" do
      scope = owner_scope()
      place = place_fixture()
      image = image_fixture(%{author_uri: scope.person.uri})
      friend = person_fixture()

      assert {:ok, %Entry{type: :post, published_at_utc: nil} = post} =
               AppEntries.create_post(
                 scope,
                 %{
                   "name" => "Title",
                   "content" => "Body",
                   "place_ids" => [place.id],
                   "image_ids" => [image.id],
                   "tags" => ["Walks"],
                   "companion_uris" => [friend.uri]
                 },
                 @urls
               )

      assert {post.name, post.content} == {"Title", "Body"}
      assert post.uri == "https://revix.test/posts/#{post.id}"
      assert image_ids(post) == [image.id]
      assert tag_names(post) == ["Walks"]
      assert companion_uris(post) == [friend.uri]
      assert [%{place_uri: place_uri}] = Revix.EntryPlaces.get_places_for_entry(post.uri)
      assert place_uri == place.uri
      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "publishes in the given zone, delivering a Create" do
      scope = owner_scope()

      assert {:ok, %Entry{published_at_utc: %DateTime{}, published_tz: "Europe/Paris"} = post} =
               AppEntries.create_post(
                 scope,
                 %{"content" => "Body", "publish" => true, "published_tz" => "Europe/Paris"},
                 @urls
               )

      assert_enqueued(
        worker: DeliverEntryWorker,
        args: %{"entry_id" => post.id, "activity_type" => "Create"}
      )
    end

    test "keeps the chosen visibility" do
      assert {:ok, %Entry{visibility: :followers}} =
               AppEntries.create_post(
                 owner_scope(),
                 %{"content" => "x", "visibility" => "followers"},
                 @urls
               )
    end

    test "needs local places" do
      scope = owner_scope()

      assert {:error, {:missing, :place, "nope"}} =
               AppEntries.create_post(scope, %{"place_ids" => ["nope"]}, @urls)
    end

    test "is for the owner only" do
      for scope <- [person_scope_fixture(), contributor_scope()] do
        assert AppEntries.create_post(scope, %{"content" => "x"}, @urls) == {:error, :forbidden}
      end

      assert Repo.aggregate(Entry, :count) == 0
    end

    test "rejects text Postgres can't store, and no visibility" do
      for {attrs, field} <- [
            {%{"content" => "a\0b"}, :content},
            {%{"name" => "a\0b"}, :name},
            {%{"visibility" => nil}, :visibility}
          ],
          mode <- [%{}, %{"publish" => true, "published_tz" => "UTC"}] do
        assert {:error, changeset} =
                 AppEntries.create_post(owner_scope(), Map.merge(attrs, mode), @urls)

        assert [{^field, [_]}] = Map.to_list(errors_on(changeset))
      end
    end

    test "publishing needs a zone" do
      scope = owner_scope()

      assert {:error, %Ecto.Changeset{}} =
               AppEntries.create_post(scope, %{"content" => "x", "publish" => true}, @urls)

      refute_enqueued(worker: DeliverEntryWorker)
    end
  end

  describe "creating with an idempotency key" do
    setup do
      scope = owner_scope()
      %{scope: scope, grant: sign_in(scope)}
    end

    test "returns the first check-in, delivered once", %{scope: scope, grant: grant} do
      once = {grant.id, "k1"}
      attrs = %{"publish" => true, "tags" => ["Coffee"]}
      {:ok, first} = create_checkin(scope, attrs, once: once, now: @now)
      later = DateTime.add(@now, 86_399)

      # Whatever the retry says.
      assert {:ok, again} = create_checkin(scope, %{"place_id" => "x"}, once: once, now: later)
      assert {again.id, again.content, again.place.id} == {first.id, "Coffee", first.place.id}
      assert {entry_count(), creates()} == {1, 1}

      later = DateTime.add(@now, 86_400)
      assert {:ok, next_day} = create_checkin(scope, attrs, once: once, now: later)
      refute next_day.id == first.id
    end

    test "returns the first post, delivered once", %{scope: scope, grant: grant} do
      attrs = %{"content" => "Body", "publish" => true, "published_tz" => "UTC"}
      opts = [once: {grant.id, "k1"}]
      {:ok, first} = AppEntries.create_post(scope, attrs, @urls, opts)

      assert {:ok, again} = AppEntries.create_post(scope, %{"content" => "New"}, @urls, opts)
      assert {again.id, again.content} == {first.id, "Body"}
      assert {entry_count(), creates()} == {1, 1}
    end

    test "a refused create doesn't use up its key", %{scope: scope, grant: grant} do
      opts = [once: {grant.id, "k1"}]
      assert {:error, _} = create_checkin(scope, %{"image_ids" => ["x"]}, opts)
      assert {:ok, _} = create_checkin(scope, %{}, opts)
    end

    test "refuses a key used for another kind of entry", %{scope: scope, grant: grant} do
      opts = [once: {grant.id, "k1"}]
      {:ok, _} = create_checkin(scope, %{}, opts)

      assert AppEntries.create_post(scope, %{"content" => "x"}, @urls, opts) ==
               {:error,
                {:invalid_field, :idempotency_key, "was already used for another kind of entry"}}

      assert entry_count() == 1
    end

    test "racing requests save once", %{scope: scope, grant: grant} do
      attrs = checkin_attrs(%{"publish" => true, "tags" => ["Coffee"]})

      ids =
        1..8
        |> Task.async_stream(
          fn _ -> AppEntries.create_checkin(scope, attrs, @urls, once: {grant.id, "k1"}) end,
          max_concurrency: 8
        )
        |> Enum.map(fn {:ok, {:ok, checkin}} -> checkin.id end)

      assert [_] = Enum.uniq(ids)
      assert {entry_count(), creates()} == {1, 1}
    end
  end

  describe "update_checkin/4" do
    test "edits the author's draft, replacing photos and tags" do
      scope = contributor_scope()
      old = image_fixture(%{author_uri: scope.person.uri})
      new = image_fixture(%{author_uri: scope.person.uri})

      {:ok, draft} =
        create_checkin(scope, %{"image_ids" => [old.id], "tags" => ["Old"]})

      assert {:ok, updated} =
               AppEntries.update_checkin(
                 scope,
                 draft.id,
                 %{"content" => "Tea", "image_ids" => [new.id], "tags" => ["New"]},
                 @urls
               )

      assert updated.content == "Tea"
      assert image_ids(updated) == [new.id]
      assert tag_names(updated) == ["New"]
      refute Repo.get(Image, old.id)
      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "keeps photos and tags it isn't given" do
      scope = contributor_scope()
      image = image_fixture(%{author_uri: scope.person.uri})
      {:ok, draft} = create_checkin(scope, %{"image_ids" => [image.id], "tags" => ["Kept"]})

      {:ok, updated} = AppEntries.update_checkin(scope, draft.id, %{"content" => "x"}, @urls)

      assert image_ids(updated) == [image.id]
      assert tag_names(updated) == ["Kept"]
    end

    test "delivers an Update for a published checkin" do
      scope = person_scope_fixture()
      checkin = checkin_fixture(%{author_uri: scope.person.uri, place_uri: place_fixture().uri})

      assert {:ok, %Entry{content: "Later"}} =
               AppEntries.update_checkin(scope, checkin.id, %{"content" => "Later"}, @urls)

      assert_enqueued(
        worker: DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Update"}
      )
    end

    test "keeps edits to a checkin past the push window local" do
      scope = person_scope_fixture()
      old = DateTime.add(DateTime.utc_now(:second), -31, :day)

      checkin =
        checkin_fixture(%{
          author_uri: scope.person.uri,
          place_uri: place_fixture().uri,
          published_at_utc: old
        })

      assert {:ok, %Entry{content: "Later"}} =
               AppEntries.update_checkin(scope, checkin.id, %{"content" => "Later"}, @urls)

      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "refuses someone else's checkin" do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})

      assert {:error, :forbidden} =
               AppEntries.update_checkin(person_scope_fixture(), checkin.id, %{}, @urls)
    end

    test "hides someone else's draft" do
      {:ok, draft} = create_checkin(person_scope_fixture())

      assert {:error, :not_found} =
               AppEntries.update_checkin(person_scope_fixture(), draft.id, %{}, @urls)
    end

    test "rejects bad references without saving" do
      scope = person_scope_fixture()
      {:ok, draft} = create_checkin(scope)

      assert {:error, {:missing, :image, "nope"}} =
               AppEntries.update_checkin(
                 scope,
                 draft.id,
                 %{"content" => "x", "image_ids" => ["nope"]},
                 @urls
               )

      assert Repo.get(Entry, draft.id).content == "Coffee"
    end

    test "returns the changeset for invalid fields" do
      scope = person_scope_fixture()
      {:ok, draft} = create_checkin(scope)

      assert {:error, %Ecto.Changeset{}} =
               AppEntries.update_checkin(scope, draft.id, %{"visibility" => "everyone"}, @urls)
    end
  end

  describe "update_post/4" do
    test "edits the author's draft" do
      scope = person_scope_fixture()
      post = draft_post_fixture(%{author_uri: scope.person.uri})

      assert {:ok, %Entry{name: "New", modified_at_utc: nil, published_at_utc: nil}} =
               AppEntries.update_post(scope, post.id, %{"name" => "New"}, @urls)

      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "rejects text Postgres can't store, and no visibility" do
      scope = person_scope_fixture()
      draft = draft_post_fixture(%{author_uri: scope.person.uri})
      post = post_fixture(%{author_uri: scope.person.uri})

      for {entry, field, value} <- [
            {draft, :content, "a\0b"},
            {draft, :name, "a\0b"},
            {draft, :visibility, nil},
            {post, :content, "a\0b"},
            {post, :name, "a\0b"}
          ] do
        attrs = %{to_string(field) => value}
        assert {:error, changeset} = AppEntries.update_post(scope, entry.id, attrs, @urls)
        assert [{^field, [_]}] = Map.to_list(errors_on(changeset))
      end
    end

    test "keeps edits to a post past the push window local" do
      scope = person_scope_fixture()
      old = DateTime.add(DateTime.utc_now(:second), -31, :day)
      post = post_fixture(%{author_uri: scope.person.uri, published_at_utc: old})

      assert {:ok, %Entry{content: "Later"}} =
               AppEntries.update_post(scope, post.id, %{"content" => "Later"}, @urls)

      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "delivers an Update for a published post, with its new URL" do
      scope = person_scope_fixture()
      post = post_fixture(%{author_uri: scope.person.uri})

      assert {:ok, %Entry{content: "Later"} = updated} =
               AppEntries.update_post(scope, post.id, %{"content" => "Later"}, @urls)

      assert updated.url == "https://revix.test/posts/#{post.id}"

      assert [_once] =
               all_enqueued(
                 worker: DeliverEntryWorker,
                 args: %{"entry_id" => post.id, "activity_type" => "Update"}
               )
    end

    test "refuses someone else's post" do
      post = post_fixture()

      assert {:error, :forbidden} =
               AppEntries.update_post(person_scope_fixture(), post.id, %{}, @urls)
    end

    test "a checkin is not a post" do
      scope = person_scope_fixture()
      {:ok, checkin} = create_checkin(scope)

      assert {:error, :not_found} = AppEntries.update_post(scope, checkin.id, %{}, @urls)
    end
  end

  describe "publish_checkin/2" do
    test "publishes the author's draft" do
      scope = person_scope_fixture()
      {:ok, draft} = create_checkin(scope)

      assert {:ok, %Entry{published_at_utc: %DateTime{}}} =
               AppEntries.publish_checkin(scope, draft.id)

      assert_enqueued(
        worker: DeliverEntryWorker,
        args: %{"entry_id" => draft.id, "activity_type" => "Create"}
      )
    end

    test "a published checkin is not a draft" do
      scope = person_scope_fixture()
      checkin = checkin_fixture(%{author_uri: scope.person.uri, place_uri: place_fixture().uri})

      assert {:error, :not_draft} = AppEntries.publish_checkin(scope, checkin.id)
    end

    test "refuses someone else's checkin" do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      assert {:error, :forbidden} = AppEntries.publish_checkin(person_scope_fixture(), checkin.id)
    end
  end

  describe "publish_post/4" do
    test "publishes the author's draft in the given zone" do
      scope = person_scope_fixture()
      post = draft_post_fixture(%{author_uri: scope.person.uri})

      assert {:ok, %Entry{published_tz: "Asia/Tokyo", published_at_utc: %DateTime{}}} =
               AppEntries.publish_post(scope, post.id, %{"published_tz" => "Asia/Tokyo"}, @urls)

      assert_enqueued(
        worker: DeliverEntryWorker,
        args: %{"entry_id" => post.id, "activity_type" => "Create"}
      )
    end

    test "needs a zone" do
      scope = person_scope_fixture()
      post = draft_post_fixture(%{author_uri: scope.person.uri})

      assert {:error, %Ecto.Changeset{} = changeset} =
               AppEntries.publish_post(scope, post.id, %{}, @urls)

      assert errors_on(changeset) == %{published_tz: ["can't be blank"]}
    end

    test "refuses someone else's published post" do
      post = post_fixture()

      assert {:error, :forbidden} =
               AppEntries.publish_post(person_scope_fixture(), post.id, %{}, @urls)
    end

    test "hides someone else's draft" do
      post = draft_post_fixture()

      assert {:error, :not_found} =
               AppEntries.publish_post(person_scope_fixture(), post.id, %{}, @urls)
    end
  end

  describe "list_own_entries/2" do
    test "the person's published checkins and posts, newest first" do
      scope = person_scope_fixture()
      uri = scope.person.uri
      place = place_fixture()
      older = checkin_fixture(%{author_uri: uri, place_uri: place.uri})

      newer =
        post_fixture(%{
          author_uri: uri,
          published_at_utc: DateTime.add(older.published_at_utc, 60, :second)
        })

      _draft = draft_post_fixture(%{author_uri: uri})
      _theirs = post_fixture()

      assert Enum.map(AppEntries.list_own_entries(scope), & &1.id) == [newer.id, older.id]
      assert Enum.map(AppEntries.list_own_entries(scope, limit: 1), & &1.id) == [newer.id]
    end
  end
end
