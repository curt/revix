defmodule Revix.TagsTest do
  use Revix.DataCase, async: true

  import Ecto.Query
  import Revix.EntriesFixtures
  import Revix.TagsFixtures
  import Revix.TracesFixtures

  alias Revix.Repo
  alias Revix.Tags
  alias Revix.Tags.{EntryTag, Tag, TraceTag}

  defp uri_fn, do: &"https://example.com/tags/#{&1}"

  # Collects the entries passed to the re-delivery callback.
  defp capture_changed do
    test = self()
    [on_entries_changed: fn entries -> send(test, {:changed, Enum.map(entries, & &1.id)}) end]
  end

  setup do
    %{scope: scope_fixture(:contributor)}
  end

  # Transaction-level advisory locks last until the test's own sandbox
  # transaction ends, so a lock taken during the test is still visible.
  defp advisory_locks do
    Repo.one(
      from l in fragment("pg_locks"),
        where: l.locktype == "advisory" and l.pid == fragment("pg_backend_pid()"),
        select: count()
    )
  end

  describe "get_tag/1" do
    test "returns the tag" do
      tag = tag_fixture()
      assert {:ok, %Tag{id: id}} = Tags.get_tag(tag.id)
      assert id == tag.id
    end

    test "is not found for an unknown id" do
      assert Tags.get_tag("12345678901") == {:error, :not_found}
    end

    test "is not found for a malformed id" do
      assert Tags.get_tag("not-an-id") == {:error, :not_found}
    end
  end

  describe "can_create?/1" do
    test "is true for contributors and owners" do
      assert Tags.can_create?(scope_fixture(:contributor))
      assert Tags.can_create?(scope_fixture(:owner))
    end

    test "is false for plain users and visitors" do
      refute Tags.can_create?(scope_fixture(:user))
      refute Tags.can_create?(nil)
    end
  end

  describe "can_edit?/2" do
    test "is true only for the tag's author", %{scope: scope} do
      assert Tags.can_edit?(scope, tag_fixture(%{author_uri: scope.person.uri}))
      refute Tags.can_edit?(scope, tag_fixture())
      refute Tags.can_edit?(nil, tag_fixture())
    end
  end

  describe "create_tag/3" do
    test "creates a local tag owned by the scope's person", %{scope: scope} do
      assert {:ok, tag} = Tags.create_tag(scope, %{"name" => "Camino de Santiago"}, uri_fn())
      assert tag.author_uri == scope.person.uri
      assert tag.slug == "camino-de-santiago"
      assert tag.origin == :local
      assert tag.uri == "https://example.com/tags/#{tag.id}"
      assert Repo.get(Tag, tag.id)
    end

    test "ignores an author given in the attributes", %{scope: scope} do
      attrs = %{"name" => "Mine", "author_uri" => "https://elsewhere.example/p"}
      assert {:ok, tag} = Tags.create_tag(scope, attrs, uri_fn())
      assert tag.author_uri == scope.person.uri
    end

    test "is unauthorized for plain users" do
      assert Tags.create_tag(scope_fixture(:user), %{"name" => "x"}, uri_fn()) ==
               {:error, :unauthorized}
    end

    test "rejects a slug the author already uses", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Hiking"})
      assert {:error, changeset} = Tags.create_tag(scope, %{"name" => "hiking"}, uri_fn())
      assert %{slug: ["has already been taken"]} = errors_on(changeset)
    end

    test "rejects a name whose hashtag the author already uses", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Coffee Walks"})
      assert {:error, changeset} = Tags.create_tag(scope, %{"name" => "CoffeeWalks"}, uri_fn())
      assert %{name: ["you already have this tag"]} = errors_on(changeset)
    end

    test "allows a slug another author uses", %{scope: scope} do
      tag_fixture(%{name: "Hiking"})
      assert {:ok, %Tag{slug: "hiking"}} = Tags.create_tag(scope, %{"name" => "Hiking"}, uri_fn())
    end

    # Imports take the same lock, so they can't race a tag created here.
    test "holds the author's tag lock", %{scope: scope} do
      {:ok, _} = Tags.create_tag(scope, %{"name" => "Hiking"}, uri_fn())
      assert advisory_locks() == 1
    end
  end

  describe "find_or_create_tag/3" do
    test "returns the author's tag with the same slug", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri, name: "Camino de Santiago"})
      assert {:ok, found} = Tags.find_or_create_tag(scope, " camino DE santiago ", uri_fn())
      assert found.id == tag.id
    end

    test "returns the author's tag with the same hashtag", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri, name: "Coffee Walks"})
      assert {:ok, found} = Tags.find_or_create_tag(scope, "coffeewalks", uri_fn())
      assert found.id == tag.id
    end

    test "prefers the tag with the same hashtag over one with the same slug", %{scope: scope} do
      # Inserted first, so it would win if the lookup didn't prefer the hashtag.
      _by_slug = tag_fixture(%{author_uri: scope.person.uri, name: "Tea", slug: "coffeewalks"})
      by_hashtag = tag_fixture(%{author_uri: scope.person.uri, name: "Coffee Walks"})

      assert {:ok, found} = Tags.find_or_create_tag(scope, "CoffeeWalks", uri_fn())
      assert found.id == by_hashtag.id
    end

    test "creates the tag when the author has none with that slug", %{scope: scope} do
      tag_fixture(%{name: "Hiking"})
      assert {:ok, tag} = Tags.find_or_create_tag(scope, "Hiking", uri_fn())
      assert tag.author_uri == scope.person.uri
      assert Repo.aggregate(Tag, :count) == 2
    end

    test "is unauthorized for plain users" do
      assert Tags.find_or_create_tag(scope_fixture(:user), "Hiking", uri_fn()) ==
               {:error, :unauthorized}
    end

    test "returns the changeset for a name with no slug", %{scope: scope} do
      assert {:error, %Ecto.Changeset{}} = Tags.find_or_create_tag(scope, "!!!", uri_fn())
    end

    test "holds the author's tag lock while finding", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Hiking"})
      {:ok, _} = Tags.find_or_create_tag(scope, "Hiking", uri_fn())
      assert advisory_locks() == 1
    end
  end

  describe "update_tag/4" do
    test "changes the name and content and re-delivers published local entries", %{
      scope: scope
    } do
      tag = tag_fixture(%{author_uri: scope.person.uri, name: "Old"})
      published = checkin_fixture(%{author_uri: scope.person.uri})
      draft = draft_post_fixture(%{author_uri: scope.person.uri})
      remote = checkin_fixture(%{origin: :remote})
      for entry <- [published, draft, remote], do: entry_tag_fixture(entry, tag)

      assert {:ok, updated} =
               Tags.update_tag(
                 scope,
                 tag,
                 %{"name" => "New", "content" => "*x*"},
                 capture_changed()
               )

      assert updated.name == "New"
      assert updated.slug == "old"
      assert updated.content_html =~ "<em>x</em>"
      assert_received {:changed, [id]}
      assert id == published.id
    end

    test "by default queues an Update for each published local entry", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      entry_tag_fixture(entry, tag)

      assert {:ok, _} = Tags.update_tag(scope, tag, %{"name" => "Renamed"})

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => entry.id, "activity_type" => "Update"}
      )
    end

    test "rejects a name another of the author's tags has as its hashtag", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Coffee Walks"})
      tag = tag_fixture(%{author_uri: scope.person.uri, name: "Tea"})

      assert {:error, changeset} =
               Tags.update_tag(scope, tag, %{"name" => "COFFEE WALKS"}, capture_changed())

      assert %{name: ["you already have this tag"]} = errors_on(changeset)
    end

    test "is unauthorized for anyone but the author", %{scope: scope} do
      tag = tag_fixture()

      assert Tags.update_tag(scope, tag, %{"name" => "New"}, capture_changed()) ==
               {:error, :unauthorized}

      refute_received {:changed, _}
    end

    test "returns the changeset and re-delivers nothing when invalid", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri})

      assert {:error, %Ecto.Changeset{}} =
               Tags.update_tag(scope, tag, %{"name" => ""}, capture_changed())

      refute_received {:changed, _}
    end

    test "holds the author's tag lock", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      {:ok, _} = Tags.update_tag(scope, tag, %{"name" => "New"}, capture_changed())
      assert advisory_locks() == 1
    end
  end

  describe "update_tag_slug/4" do
    test "changes only the slug and re-delivers", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri, name: "Old"})
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      entry_tag_fixture(entry, tag)

      assert {:ok, updated} =
               Tags.update_tag_slug(scope, tag, %{"slug" => "renamed"}, capture_changed())

      assert updated.slug == "renamed"
      assert updated.name == "Old"
      assert_received {:changed, [id]}
      assert id == entry.id
    end

    test "rejects a slug the author already uses", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Taken"})
      tag = tag_fixture(%{author_uri: scope.person.uri, name: "Other"})

      assert {:error, changeset} =
               Tags.update_tag_slug(scope, tag, %{"slug" => "taken"}, capture_changed())

      assert %{slug: ["has already been taken"]} = errors_on(changeset)
    end

    test "is unauthorized for anyone but the author", %{scope: scope} do
      assert Tags.update_tag_slug(scope, tag_fixture(), %{"slug" => "x"}, capture_changed()) ==
               {:error, :unauthorized}

      assert advisory_locks() == 0
    end

    test "holds the author's tag lock", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      {:ok, _} = Tags.update_tag_slug(scope, tag, %{"slug" => "renamed"}, capture_changed())
      assert advisory_locks() == 1
    end
  end

  describe "delete_tag/3" do
    test "removes the tag and its links but keeps the entries and traces", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      trace = trace_fixture(%{author_uri: scope.person.uri})
      entry_tag_fixture(entry, tag)
      trace_tag_fixture(trace, tag)

      assert {:ok, %Tag{}} = Tags.delete_tag(scope, tag, capture_changed())
      refute Repo.get(Tag, tag.id)
      assert Repo.aggregate(EntryTag, :count) == 0
      assert Repo.aggregate(TraceTag, :count) == 0
      assert Repo.get(Revix.Entries.Entry, entry.id)
      assert Repo.get(Revix.Traces.Trace, trace.id)
      assert_received {:changed, [id]}
      assert id == entry.id
    end

    test "is not found when the tag is already gone", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      Repo.delete!(tag)

      assert Tags.delete_tag(scope, tag, capture_changed()) == {:error, :not_found}
      refute_received {:changed, _}
    end

    test "is unauthorized for anyone but the author", %{scope: scope} do
      tag = tag_fixture()
      assert Tags.delete_tag(scope, tag, capture_changed()) == {:error, :unauthorized}
      assert Repo.get(Tag, tag.id)
    end
  end

  describe "entry_retagged/2" do
    test "re-delivers a published local entry", %{scope: scope} do
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      assert :ok = Tags.entry_retagged(entry, capture_changed())
      assert_received {:changed, [id]}
      assert id == entry.id
    end

    test "by default queues an Update", %{scope: scope} do
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      Tags.entry_retagged(entry)

      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => entry.id, "activity_type" => "Update"}
      )
    end

    test "leaves drafts, tombstoned and remote entries alone", %{scope: scope} do
      draft = draft_post_fixture(%{author_uri: scope.person.uri})

      gone = %{
        checkin_fixture(%{author_uri: scope.person.uri})
        | tombstoned_at: DateTime.utc_now()
      }

      remote =
        post_fixture(%{type: :note, origin: :remote, author_uri: "https://remote.example/u"})

      for entry <- [draft, gone, remote] do
        assert :ok = Tags.entry_retagged(entry, capture_changed())
      end

      refute_received {:changed, _}
    end
  end

  describe "tag_entry/3 and untag_entry/3" do
    setup %{scope: scope} do
      %{
        tag: tag_fixture(%{author_uri: scope.person.uri}),
        entry: checkin_fixture(%{author_uri: scope.person.uri})
      }
    end

    test "links the tag, once", %{scope: scope, tag: tag, entry: entry} do
      assert {:ok, %EntryTag{} = first} = Tags.tag_entry(scope, entry, tag)
      assert {:ok, again} = Tags.tag_entry(scope, entry, tag)
      assert again.id == first.id
      assert [%Tag{id: id}] = Tags.list_tags_for_entry(entry)
      assert id == tag.id
    end

    test "is unauthorized with someone else's tag", %{scope: scope, entry: entry} do
      assert Tags.tag_entry(scope, entry, tag_fixture()) == {:error, :unauthorized}
    end

    test "is unauthorized on someone else's entry", %{scope: scope, tag: tag} do
      assert Tags.tag_entry(scope, checkin_fixture(), tag) == {:error, :unauthorized}
    end

    test "is unauthorized for a plain user tagging their own entry with their own tag" do
      scope = scope_fixture(:user)
      tag = tag_fixture(%{author_uri: scope.person.uri})
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      assert Tags.tag_entry(scope, entry, tag) == {:error, :unauthorized}
    end

    test "untagging removes only the link", %{scope: scope, tag: tag, entry: entry} do
      entry_tag_fixture(entry, tag)
      assert Tags.untag_entry(scope, entry, tag) == :ok
      assert Tags.list_tags_for_entry(entry) == []
      assert Repo.get(Tag, tag.id)
    end

    test "untagging an untagged entry is not found", %{scope: scope, tag: tag, entry: entry} do
      assert Tags.untag_entry(scope, entry, tag) == {:error, :not_found}
    end

    test "untagging is unauthorized for others", %{tag: tag, entry: entry} do
      entry_tag_fixture(entry, tag)
      assert Tags.untag_entry(scope_fixture(:contributor), entry, tag) == {:error, :unauthorized}
    end
  end

  describe "tag_trace/3 and untag_trace/3" do
    setup %{scope: scope} do
      %{
        tag: tag_fixture(%{author_uri: scope.person.uri}),
        trace: trace_fixture(%{author_uri: scope.person.uri})
      }
    end

    test "links the tag, once", %{scope: scope, tag: tag, trace: trace} do
      assert {:ok, %TraceTag{} = first} = Tags.tag_trace(scope, trace, tag)
      assert {:ok, again} = Tags.tag_trace(scope, trace, tag)
      assert again.id == first.id
      assert [%Tag{id: id}] = Tags.list_tags_for_trace(trace)
      assert id == tag.id
    end

    test "is unauthorized on someone else's trace", %{scope: scope, tag: tag} do
      assert Tags.tag_trace(scope, trace_fixture(), tag) == {:error, :unauthorized}
    end

    test "untagging removes only the link", %{scope: scope, tag: tag, trace: trace} do
      trace_tag_fixture(trace, tag)
      assert Tags.untag_trace(scope, trace, tag) == :ok
      assert Tags.list_tags_for_trace(trace) == []
    end

    test "untagging an untagged trace is not found", %{scope: scope, tag: tag, trace: trace} do
      assert Tags.untag_trace(scope, trace, tag) == {:error, :not_found}
    end

    test "untagging is unauthorized for others", %{tag: tag, trace: trace} do
      trace_tag_fixture(trace, tag)
      assert Tags.untag_trace(scope_fixture(:contributor), trace, tag) == {:error, :unauthorized}
    end
  end

  describe "listing" do
    test "list_tags_for_entry/1 orders by name", %{scope: scope} do
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      b = tag_fixture(%{author_uri: scope.person.uri, name: "Beta"})
      a = tag_fixture(%{author_uri: scope.person.uri, name: "alpha"})
      entry_tag_fixture(entry, b)
      entry_tag_fixture(entry, a)
      assert Enum.map(Tags.list_tags_for_entry(entry), & &1.name) == ["alpha", "Beta"]
    end
  end

  describe "search_own_tags/2" do
    test "matches the scope's own tags by name or slug, by name", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Camino de Santiago"})
      tag_fixture(%{author_uri: scope.person.uri, name: "Camping"})
      tag_fixture(%{author_uri: scope.person.uri, name: "Hiking"})
      tag_fixture(%{name: "Camel"})

      assert Enum.map(Tags.search_own_tags(scope, "cam"), & &1.name) ==
               ["Camino de Santiago", "Camping"]

      assert Enum.map(Tags.search_own_tags(scope, "de-sant"), & &1.name) ==
               ["Camino de Santiago"]
    end

    test "matches by hashtag, ignoring spaces and case", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Coffee Walks"})
      tag_fixture(%{author_uri: scope.person.uri, name: "Tea"})

      assert Enum.map(Tags.search_own_tags(scope, "COFFEEWALK"), & &1.name) == ["Coffee Walks"]
      assert Enum.map(Tags.search_own_tags(scope, "feewal"), & &1.name) == ["Coffee Walks"]
      assert Enum.map(Tags.search_own_tags(scope, "Coffee W"), & &1.name) == ["Coffee Walks"]
      assert Enum.map(Tags.search_own_tags(scope, "coffeew"), & &1.name) == ["Coffee Walks"]
      assert Enum.map(Tags.search_own_tags(scope, "coffee walks!"), & &1.name) == ["Coffee Walks"]
    end

    test "is empty for a blank query", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Hiking"})
      assert Tags.search_own_tags(scope, "  ") == []
    end

    test "treats LIKE wildcards literally", %{scope: scope} do
      tag_fixture(%{author_uri: scope.person.uri, name: "Hiking"})
      assert Tags.search_own_tags(scope, "%") == []
    end
  end

  describe "sync_remote_entry_tags/2" do
    @remote_author "https://remote.example/users/alice"

    defp remote_note,
      do: post_fixture(%{type: :note, origin: :remote, author_uri: @remote_author})

    test "creates remote tags for the note's author and links them" do
      note = remote_note()

      assert :ok =
               Tags.sync_remote_entry_tags(note, [
                 %{name: "Camino de Santiago", href: "https://remote.example/tags/camino"}
               ])

      assert [tag] = Tags.list_tags_for_entry(note)
      assert tag.origin == :remote
      assert tag.author_uri == @remote_author
      assert tag.slug == "camino-de-santiago"
      assert tag.uri == "https://remote.example/tags/camino"
    end

    test "keys remote tags by hashtag, so names with the same slug stay apart" do
      note = remote_note()

      Tags.sync_remote_entry_tags(note, [%{name: "Café", href: "h1"}, %{name: "cafe", href: "h2"}])

      assert note |> Tags.list_tags_for_entry() |> Enum.map(&{&1.slug, &1.hashtag}) |> Enum.sort() ==
               [{"cafe", "cafe"}, {"cafe", "café"}]
    end

    test "reuses the author's tag with the same hashtag, under any spelling" do
      existing = tag_fixture(%{author_uri: @remote_author, name: "Coffee Walks", origin: :remote})
      note = remote_note()
      Tags.sync_remote_entry_tags(note, [%{name: "CoffeeWalks", href: "h"}])

      assert [%Tag{id: id, name: "CoffeeWalks", slug: "coffeewalks"}] =
               Tags.list_tags_for_entry(note)

      assert id == existing.id

      other = remote_note()
      Tags.sync_remote_entry_tags(other, [%{name: "Coffee-Walks", href: "h"}])
      assert [%Tag{id: ^id, slug: "coffee-walks"}] = Tags.list_tags_for_entry(other)
    end

    test "cuts names longer than a tag name may be" do
      note = remote_note()
      Tags.sync_remote_entry_tags(note, [%{name: String.duplicate("a", 5000), href: "h"}])
      assert [%Tag{name: name}] = Tags.list_tags_for_entry(note)
      assert String.length(name) == 100
    end

    test "reuses the author's tag with the same slug, keeping its latest name and link" do
      existing =
        tag_fixture(%{author_uri: @remote_author, name: "hiking", origin: :remote, uri: "old"})

      note = remote_note()
      Tags.sync_remote_entry_tags(note, [%{name: "Hiking", href: "https://remote.example/h"}])

      assert [%Tag{id: id, name: "Hiking", uri: "https://remote.example/h"}] =
               Tags.list_tags_for_entry(note)

      assert id == existing.id
    end

    test "replaces the note's links and drops tags no longer used" do
      note = remote_note()
      Tags.sync_remote_entry_tags(note, [%{name: "Old", href: "h1"}, %{name: "Kept", href: "h2"}])
      other = remote_note()
      Tags.sync_remote_entry_tags(other, [%{name: "Shared", href: "h3"}])

      Tags.sync_remote_entry_tags(note, [
        %{name: "Kept", href: "h2"},
        %{name: "Shared", href: "h3"}
      ])

      assert Enum.map(Tags.list_tags_for_entry(note), & &1.name) == ["Kept", "Shared"]
      refute Repo.get_by(Tag, author_uri: @remote_author, slug: "old")
    end

    test "skips names with no hashtag and repeats" do
      note = remote_note()

      Tags.sync_remote_entry_tags(note, [
        %{name: "!!!", href: "h"},
        %{name: "☕", href: "h"},
        %{name: "A", href: "h"},
        %{name: "a", href: "h"}
      ])

      assert Enum.map(Tags.list_tags_for_entry(note), & &1.hashtag) == ["a"]
    end

    test "leaves remote replies alone: tag pages don't list them" do
      reply =
        post_fixture(%{
          type: :note,
          origin: :remote,
          author_uri: @remote_author,
          in_reply_to_uri: "https://example.com/checkins/x"
        })

      assert :ok = Tags.sync_remote_entry_tags(reply, [%{name: "Hiking", href: "h"}])
      assert Tags.list_tags_for_entry(reply) == []
      refute Repo.exists?(Tag)
    end

    test "is all or nothing" do
      note = remote_note()

      assert_raise Ecto.InvalidChangesetError, fn ->
        Tags.sync_remote_entry_tags(note, [%{name: "Good", href: "h"}, %{name: "Bad", href: 123}])
      end

      refute Repo.exists?(Tag)
    end

    test "holds the author's tag lock, so syncs and sweeps for one author take turns" do
      Tags.sync_remote_entry_tags(remote_note(), [%{name: "Hiking", href: "h"}])
      assert advisory_locks() == 1
    end

    test "leaves local entries alone", %{scope: scope} do
      entry = checkin_fixture(%{author_uri: scope.person.uri})
      assert Tags.sync_remote_entry_tags(entry, [%{name: "Hiking", href: "h"}]) == :ok
      assert Tags.list_tags_for_entry(entry) == []
    end
  end

  describe "delete_unused_remote_tags/1" do
    test "holds the author's tag lock" do
      Tags.delete_unused_remote_tags(@remote_author)
      assert advisory_locks() == 1
    end

    test "deletes the author's remote tags that nothing uses" do
      author = "https://remote.example/users/alice"
      unused = tag_fixture(%{author_uri: author, origin: :remote})
      used = tag_fixture(%{author_uri: author, origin: :remote})
      entry_tag_fixture(post_fixture(%{author_uri: author, origin: :remote}), used)
      elsewhere = tag_fixture(%{origin: :remote})

      assert Tags.delete_unused_remote_tags(author) == :ok

      refute Repo.get(Tag, unused.id)
      assert Repo.get(Tag, used.id)
      assert Repo.get(Tag, elsewhere.id)
    end

    test "never deletes local tags", %{scope: scope} do
      tag = tag_fixture(%{author_uri: scope.person.uri})
      Tags.delete_unused_remote_tags(scope.person.uri)
      assert Repo.get(Tag, tag.id)
    end
  end
end
