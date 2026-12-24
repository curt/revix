defmodule Revix.AppRepliesTest do
  use Revix.DataCase, async: true

  import Revix.AppAuthFixtures
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures

  alias Revix.AppAuth.Grant
  alias Revix.AppReplies
  alias Revix.AppIdempotency.Key
  alias Revix.Entries
  alias Revix.Entries.{Conversations, Entry}
  alias Revix.Workers.DeliverEntryWorker

  @now ~U[2026-12-01 12:00:00Z]
  @urls %{
    note_uri: &__MODULE__.uri/1,
    note_url: &__MODULE__.url/1
  }

  def uri(id), do: "https://example.com/notes/#{id}"
  def url(id), do: "https://example.com/n/#{id}"

  setup do
    scope = person_scope_fixture()
    post = post_fixture()
    Phoenix.PubSub.subscribe(Revix.PubSub, "context:#{post.context}")
    %{scope: scope, post: post, grant: sign_in(scope)}
  end

  defp sign_in(scope) do
    %{access_token: token} = grant_fixture(scope)
    Repo.get_by!(Grant, access_token_hash: :crypto.hash(:sha256, token))
  end

  defp reply(scope, parent, opts \\ [], content \\ "Hello **there**") do
    AppReplies.create_reply(
      scope,
      parent.id,
      %{"content" => content, "published_tz" => "Europe/Paris"},
      @urls,
      opts
    )
  end

  defp note_count, do: Repo.aggregate(where(Entry, type: :note), :count)

  defp delivered do
    for %{args: %{"activity_type" => "Create"} = args} <- all_enqueued(worker: DeliverEntryWorker),
        do: args
  end

  describe "create_reply/5" do
    test "posts to the entry's thread, and announces it", %{scope: scope, post: post} do
      assert {:ok, note} = reply(scope, post)

      assert %{type: :note, origin: :local, published_tz: "Europe/Paris"} = note
      assert note.content_html =~ "<strong>there</strong>"
      assert note.author_uri == scope.person.uri
      assert note.in_reply_to_uri == post.uri
      assert note.context == post.context
      assert {note.uri, note.url} == {uri(note.id), url(note.id)}

      assert %{author: %{id: author_id}, in_reply_to: %{id: parent_id}, entry_images: []} = note
      assert {author_id, parent_id} == {scope.person.id, post.id}

      id = note.id
      assert_received {:note_created, %{id: ^id}}
      assert delivered() == [%{"entry_id" => id, "activity_type" => "Create"}]
    end

    test "files a reply to a reply under the root's thread", %{scope: scope, post: post} do
      stray =
        remote_note_fixture(%{in_reply_to_uri: post.uri, context: "https://remote.example/c/1"})

      assert {:ok, note} = reply(scope, stray)
      assert {note.in_reply_to_uri, note.context} == {stray.uri, post.context}
      assert_received {:note_created, _}
    end

    test "answers a remote note with no thread of its own", %{scope: scope} do
      top = remote_note_fixture(%{context: nil})
      assert {:ok, %{context: context}} = reply(scope, top)
      assert context == Conversations.thread_uri(top)
      assert context == top.uri
    end

    test "refuses the author's own draft, and hides others'", ctx do
      %{scope: scope, grant: grant} = ctx
      own = draft_post_fixture(%{author_uri: scope.person.uri})

      assert {:error, :not_published} = reply(scope, own)
      assert {:error, :not_published} = reply(scope, own, once: {grant.id, "k1"})
      assert {:error, :not_found} = reply(scope, draft_post_fixture())
      assert {note_count(), delivered()} == {0, []}
    end

    test "refuses what the person may not see, before looking at the text", %{scope: scope} do
      private = post_fixture(%{visibility: :private})
      {:ok, deleted} = Entries.tombstone_entry(post_fixture(%{author_uri: scope.person.uri}))

      for parent <- [private, deleted, %{id: "x"}],
          do: assert({:error, :not_found} = reply(scope, parent, [], ""))

      assert note_count() == 0
      assert delivered() == []
    end

    test "refuses bad text or time zone, saying nothing", %{scope: scope, post: post} do
      limit = Entries.Notes.note_max_length(scope)

      assert {:error, blank} = reply(scope, post, [], " \n ")
      assert %{content: ["can't be blank"]} = errors_on(blank)
      assert {:error, long} = reply(scope, post, [], String.duplicate("a", limit + 1))
      assert %{content: [_too_long]} = errors_on(long)

      assert {:error, zone} =
               AppReplies.create_reply(scope, post.id, %{"content" => "Hi"}, @urls)

      assert %{published_tz: ["can't be blank"]} = errors_on(zone)

      refute_received {:note_created, _}
      assert {note_count(), delivered()} == {0, []}
      assert {:ok, _} = reply(scope, post, [], String.duplicate("é", limit))
    end
  end

  describe "create_reply/5 with an idempotency key" do
    test "returns the first reply, announced once", %{scope: scope, post: post, grant: grant} do
      once = [once: {grant.id, "k1"}, now: @now]
      {:ok, first} = reply(scope, post, once)
      assert_received {:note_created, _}

      other = post_fixture()

      assert {:ok, again} =
               reply(
                 scope,
                 other,
                 [once: {grant.id, "k1"}, now: DateTime.add(@now, 86_399)],
                 "New"
               )

      assert {again.id, again.content} == {first.id, first.content}
      assert %{id: author_id} = again.author
      assert author_id == scope.person.id
      assert again.in_reply_to.id == post.id

      refute_received {:note_created, _}
      assert {note_count(), length(delivered())} == {1, 1}
    end

    test "is per key, per sign-in, and forgotten after a day", ctx do
      %{scope: scope, post: post, grant: grant} = ctx
      {:ok, first} = reply(scope, post, once: {grant.id, "k1"}, now: @now)

      {:ok, other_key} = reply(scope, post, once: {grant.id, "k2"}, now: @now)
      {:ok, other_grant} = reply(scope, post, once: {sign_in(scope).id, "k1"}, now: @now)
      {:ok, no_key} = reply(scope, post, now: @now)

      later = DateTime.add(@now, 86_400)
      {:ok, next_day} = reply(scope, post, once: {grant.id, "k1"}, now: later)
      assert {:ok, repeat} = reply(scope, post, once: {grant.id, "k1"}, now: later)
      assert repeat.id == next_day.id

      ids = Enum.map([first, other_key, other_grant, no_key, next_day], & &1.id)
      assert ids == Enum.uniq(ids)
    end

    test "racing requests post once", %{scope: scope, post: post, grant: grant} do
      results =
        1..8
        |> Task.async_stream(fn _ -> reply(scope, post, once: {grant.id, "k1"}) end,
          max_concurrency: 8
        )
        |> Enum.map(fn {:ok, {:ok, note}} ->
          {note.id, note.author.id, note.in_reply_to.id, note.entry_images}
        end)

      me = scope.person.id
      parent = post.id
      assert [{_id, ^me, ^parent, []}] = Enum.uniq(results)
      assert_received {:note_created, _}
      refute_received {:note_created, _}
      assert {note_count(), length(delivered())} == {1, 1}
    end

    test "refuses a key used for another kind of entry", ctx do
      %{scope: scope, post: post, grant: grant} = ctx

      Repo.insert!(%Key{
        grant_id: grant.id,
        entry_id: post.id,
        key: "k1",
        inserted_at: DateTime.utc_now(:second)
      })

      assert reply(scope, post, once: {grant.id, "k1"}) ==
               {:error,
                {:invalid_field, :idempotency_key, "was already used for another kind of entry"}}

      assert note_count() == 0
    end

    test "a refused reply doesn't use up its key", %{scope: scope, post: post, grant: grant} do
      once = [once: {grant.id, "k1"}]
      assert {:error, %Ecto.Changeset{}} = reply(scope, post, once, "")
      assert {:ok, %{content: "Better"}} = reply(scope, post, once, "Better")
    end

    test "an entry no longer visible is not found, key or no", ctx do
      %{scope: scope, post: post, grant: grant} = ctx
      {:ok, _} = reply(scope, post, once: {grant.id, "k1"})
      Entries.tombstone_entry(post)
      assert {:error, :not_found} = reply(scope, post, once: {grant.id, "k1"})
    end

    test "a first reply deleted since comes back deleted", ctx do
      %{scope: scope, post: post, grant: grant} = ctx
      {:ok, note} = reply(scope, post, once: {grant.id, "k1"})
      Entries.tombstone_entry(note)

      assert {:ok, %{tombstoned_at: %DateTime{}}} = reply(scope, post, once: {grant.id, "k1"})
      assert note_count() == 1
    end
  end

  describe "AppIdempotency.purge_expired/1" do
    test "forgets keys a day old, keeping the replies", ctx do
      %{scope: scope, post: post, grant: grant} = ctx
      {:ok, _} = reply(scope, post, once: {grant.id, "old"}, now: DateTime.add(@now, -86_400))
      {:ok, live} = reply(scope, post, once: {grant.id, "new"}, now: DateTime.add(@now, -86_399))

      assert Revix.AppIdempotency.purge_expired(now: @now) == {:ok, 1}
      assert [%{key: "new", entry_id: entry_id}] = Repo.all(Key)
      assert entry_id == live.id
      assert note_count() == 2
    end
  end
end
