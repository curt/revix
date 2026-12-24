defmodule Revix.Entries.SaveNewTest do
  use Revix.DataCase, async: true

  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.EntryPeople.EntryPerson
  alias Revix.Workers.DeliverEntryWorker

  defp checkin_attrs do
    %{
      "content" => "Coffee",
      "starts_at_local" => NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute),
      "starts_tz" => "Etc/UTC"
    }
  end

  defp checkin_uri(id), do: "https://revix.test/checkins/#{id}"
  defp checkin_url(id, slug), do: "https://revix.test/checkins/#{id}/#{slug}"
  defp post_uri(id), do: "https://revix.test/posts/#{id}"
  defp post_url(post), do: "https://revix.test/posts/#{post.id}"

  # Each hook reports whether it ran in the transaction and whether the
  # entry's delivery was queued by then.
  defp hooks(attach_result \\ {:ok, :attached}) do
    test = self()

    [
      attach: fn entry ->
        send(test, {:attach, entry.id, Repo.in_transaction?(), delivery_queued?(entry)})
        attach_result
      end,
      after_commit: fn entry ->
        send(test, {:after_commit, entry.id, Repo.in_transaction?(), delivery_queued?(entry)})
        :after_commit_result
      end
    ]
  end

  defp delivery_queued?(entry) do
    Repo.exists?(
      from j in Oban.Job,
        where: j.worker == "Revix.Workers.DeliverEntryWorker",
        where: fragment("?->>'entry_id' = ?", j.args, ^entry.id)
    )
  end

  defp companion_uris_of(entry),
    do: entry.uri |> Revix.EntryPeople.get_companions_for_entry() |> Enum.map(& &1.person_uri)

  defp save_checkin(scope, attrs, opts),
    do:
      Entries.save_new_checkin(
        scope,
        place_fixture(),
        attrs,
        &checkin_uri/1,
        &checkin_url/2,
        opts
      )

  describe "save_new_checkin/6" do
    test "a draft is saved and attached but not broadcast or delivered" do
      Entries.subscribe_to_feed()
      scope = person_scope_fixture()
      place = place_fixture()

      assert {:ok, %Entry{published_at_utc: nil, content: "Coffee"} = checkin,
              :after_commit_result} =
               Entries.save_new_checkin(
                 scope,
                 place,
                 checkin_attrs(),
                 &checkin_uri/1,
                 &checkin_url/2,
                 hooks()
               )

      assert checkin.place_uri == place.uri
      assert checkin.uri == checkin_uri(checkin.id)
      assert checkin.url == checkin_url(checkin.id, place.slug)
      id = checkin.id
      assert_received {:attach, ^id, true, false}
      assert_received {:after_commit, ^id, false, false}
      refute_received {:checkin_created, %Entry{id: ^id}}
      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "saves a draft without hooks or a mode" do
      assert {:ok, %Entry{published_at_utc: nil}, nil} =
               save_checkin(person_scope_fixture(), checkin_attrs(), [])
    end

    test "publishing broadcasts and delivers a Create after both hooks" do
      Entries.subscribe_to_feed()

      assert {:ok, %Entry{published_at_utc: %DateTime{}} = checkin, :after_commit_result} =
               save_checkin(person_scope_fixture(), checkin_attrs(), [mode: :publish] ++ hooks())

      id = checkin.id
      assert_received {:attach, ^id, true, false}
      assert_received {:after_commit, ^id, false, false}
      assert_received {:checkin_created, %Entry{id: ^id}}

      assert [_once] =
               all_enqueued(
                 worker: DeliverEntryWorker,
                 args: %{"entry_id" => id, "activity_type" => "Create"}
               )
    end

    test "companions are saved" do
      friend = person_fixture()

      {:ok, checkin, _} =
        save_checkin(person_scope_fixture(), checkin_attrs(), companion_uris: [friend.uri])

      assert companion_uris_of(checkin) == [friend.uri]
    end

    test "an attach error undoes everything" do
      Entries.subscribe_to_feed()
      friend = person_fixture()
      scope = person_scope_fixture()
      author = scope.person.uri

      assert {:error, :nope} =
               save_checkin(
                 scope,
                 checkin_attrs(),
                 [mode: :publish, companion_uris: [friend.uri]] ++ hooks({:error, :nope})
               )

      assert Repo.aggregate(Entry, :count) == 0
      assert Repo.aggregate(EntryPerson, :count) == 0
      refute_received {:after_commit, _, _, _}
      refute_received {:checkin_created, %Entry{author_uri: ^author}}
      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "invalid attributes neither attach nor deliver" do
      assert {:error, %Ecto.Changeset{}} =
               save_checkin(
                 person_scope_fixture(),
                 %{"starts_tz" => "Etc/UTC"},
                 [mode: :publish] ++ hooks()
               )

      refute_received {:attach, _, _, _}
      refute_received {:after_commit, _, _, _}
      refute_enqueued(worker: DeliverEntryWorker)
    end
  end

  describe "save_new_post/5" do
    test "a draft is saved and attached but not broadcast or delivered" do
      Entries.subscribe_to_feed()

      assert {:ok, %Entry{published_at_utc: nil, name: "Title"} = post, :after_commit_result} =
               Entries.save_new_post(
                 person_scope_fixture(),
                 %{"name" => "Title", "content" => "Body"},
                 &post_uri/1,
                 &post_url/1,
                 hooks()
               )

      assert post.uri == post_uri(post.id)
      id = post.id
      assert_received {:attach, ^id, true, false}
      assert_received {:after_commit, ^id, false, false}
      refute_received {:post_created, %Entry{id: ^id}}
      refute_enqueued(worker: DeliverEntryWorker)
    end

    test "publishing broadcasts and delivers a Create after both hooks" do
      Entries.subscribe_to_feed()

      assert {:ok, %Entry{published_at_utc: %DateTime{}} = post, _} =
               Entries.save_new_post(
                 person_scope_fixture(),
                 %{"content" => "Body", "published_tz" => "Etc/UTC"},
                 &post_uri/1,
                 &post_url/1,
                 [mode: :publish] ++ hooks()
               )

      id = post.id
      assert_received {:attach, ^id, true, false}
      assert_received {:after_commit, ^id, false, false}
      assert_received {:post_created, %Entry{id: ^id}}

      assert [_once] =
               all_enqueued(
                 worker: DeliverEntryWorker,
                 args: %{"entry_id" => id, "activity_type" => "Create"}
               )
    end

    test "companions and places are saved" do
      friend = person_fixture()
      place = place_fixture()

      {:ok, post, nil} =
        Entries.save_new_post(
          person_scope_fixture(),
          %{"content" => "Body"},
          &post_uri/1,
          &post_url/1,
          companion_uris: [friend.uri],
          place_uris: [place.uri]
        )

      assert companion_uris_of(post) == [friend.uri]
      assert [%{place_uri: place_uri}] = Revix.EntryPlaces.get_places_for_entry(post.uri)
      assert place_uri == place.uri
    end

    test "an attach error undoes everything" do
      place = place_fixture()

      assert {:error, :nope} =
               Entries.save_new_post(
                 person_scope_fixture(),
                 %{"content" => "Body"},
                 &post_uri/1,
                 &post_url/1,
                 [place_uris: [place.uri]] ++ hooks({:error, :nope})
               )

      assert Repo.aggregate(Entry, :count) == 0
      assert Repo.aggregate(Revix.EntryPlaces.EntryPlace, :count) == 0
    end

    test "invalid attributes neither attach nor deliver" do
      assert {:error, %Ecto.Changeset{}} =
               Entries.save_new_post(
                 person_scope_fixture(),
                 %{"content" => "Body"},
                 &post_uri/1,
                 &post_url/1,
                 [mode: :publish] ++ hooks()
               )

      refute_received {:attach, _, _, _}
      refute_enqueued(worker: DeliverEntryWorker)
    end
  end
end
