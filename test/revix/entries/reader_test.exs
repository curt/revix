defmodule Revix.Entries.ReaderTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.FollowsFixtures
  import Revix.MediaFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures

  alias Revix.Ecto.Base58Id
  alias Revix.Entries
  alias Revix.Entries.Reader
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace

  @at ~U[2026-12-01 12:00:00Z]

  setup do
    [author, viewer] = for _ <- 1..2, do: person_scope_fixture()
    %{author: author, viewer: viewer}
  end

  defp companion(entry, scope) do
    Repo.insert!(%EntryPerson{
      id: Base58Id.autogenerate(),
      entry_uri: entry.uri,
      person_uri: scope.person.uri,
      type: :companion,
      origin: :local
    })
  end

  # Both reads must answer alike.
  defp visible?(entry, scope) do
    case {Reader.get_entry(entry.id, scope), Reader.get_replies(entry.id, scope)} do
      {{:ok, found}, {:ok, rows}} when is_list(rows) -> found.id == entry.id
      {{:error, :not_found}, {:error, :not_found}} -> false
    end
  end

  describe "who may read" do
    test "public and instance entries: anyone signed in", ctx do
      for v <- [:public, :instance] do
        assert visible?(post_fixture(%{visibility: v}), ctx.viewer)
      end
    end

    test "followers entries: accepted, active followers, companions and the author", ctx do
      post = post_fixture(%{author_uri: ctx.author.person.uri, visibility: :followers})
      [stranger, pending, ended, follower, companion] = for _ <- 1..5, do: person_scope_fixture()
      follow_fixture(pending.person.uri, post.author_uri, %{accepted_at: nil})
      follow_fixture(ended.person.uri, post.author_uri, %{unfollowed_at: @at})
      follow_fixture(follower.person.uri, post.author_uri)
      companion(post, companion)

      for scope <- [stranger, pending, ended], do: refute(visible?(post, scope))
      for scope <- [follower, companion, ctx.author], do: assert(visible?(post, scope))
    end

    test "private entries: companions and the author", ctx do
      checkin = checkin_fixture(%{author_uri: ctx.author.person.uri, visibility: :private})
      [follower, companion] = for _ <- 1..2, do: person_scope_fixture()
      follow_fixture(follower.person.uri, checkin.author_uri)
      companion(checkin, companion)

      refute visible?(checkin, follower)
      for scope <- [companion, ctx.author], do: assert(visible?(checkin, scope))
    end

    test "drafts: the author alone, companions too must wait", ctx do
      draft = draft_post_fixture(%{author_uri: ctx.author.person.uri})
      companion(draft, ctx.viewer)

      assert visible?(draft, ctx.author)
      refute visible?(draft, ctx.viewer)
    end

    test "deleted entries, events and unknown ids: nobody", ctx do
      uri = ctx.author.person.uri

      refute visible?(post_fixture(%{author_uri: uri, tombstoned_at: @at}), ctx.author)

      event = %{author_uri: uri, type: :event, in_reply_to_uri: post_fixture().uri}
      refute visible?(checkin_fixture(event), ctx.author)

      for id <- ["11111111111", "not-an-id", ""] do
        assert Reader.get_entry(id, ctx.viewer) == {:error, :not_found}
        assert Reader.get_replies(id, ctx.viewer) == {:error, :not_found}
      end
    end

    test "a note takes its root's visibility, however deep", ctx do
      post = post_fixture(%{author_uri: ctx.author.person.uri, visibility: :followers})
      comment = comment_fixture(ctx.author, post)
      reply = reply_fixture(ctx.author, comment)

      for note <- [comment, reply] do
        refute visible?(note, ctx.viewer)
        assert visible?(note, ctx.author)
      end

      follow_fixture(ctx.viewer.person.uri, post.author_uri)
      for note <- [comment, reply], do: assert(visible?(note, ctx.viewer))
    end

    test "writing a reply doesn't outlast losing sight of its root", ctx do
      post = post_fixture(%{author_uri: ctx.author.person.uri, visibility: :private})

      refute visible?(comment_fixture(ctx.viewer, post), ctx.viewer)
    end

    test "a note under a draft: only the draft's author", ctx do
      draft = draft_post_fixture(%{author_uri: ctx.author.person.uri})
      note = draft_comment_fixture(ctx.author, draft)

      assert visible?(note, ctx.author)
      refute visible?(note, ctx.viewer)
    end

    test "deleted notes, and local ones whose parent is gone: nobody", ctx do
      post = post_fixture()
      {:ok, deleted} = ctx.viewer |> comment_fixture(post) |> Entries.tombstone_entry()
      stray = comment_fixture(ctx.viewer, post)
      Repo.delete!(post)

      refute visible?(deleted, ctx.viewer)
      refute visible?(stray, ctx.viewer)
    end

    test "a reply under a deleted post stays readable, as on its own page", ctx do
      post = post_fixture(%{tombstoned_at: @at})

      assert visible?(comment_fixture(ctx.author, post), ctx.viewer)
    end

    test "remote check-ins and notes, with or without a stored parent: anyone signed in", ctx do
      unfetched = "https://elsewhere.example/missing"

      for entry <- [
            checkin_fixture(%{origin: :remote}),
            remote_note_fixture(),
            remote_note_fixture(%{in_reply_to_uri: unfetched})
          ] do
        assert visible?(entry, ctx.viewer)
      end
    end
  end

  test "get_entry/2 loads what an entry shows, whatever its type", ctx do
    place = place_fixture()
    author = ctx.author.person
    checkin = checkin_fixture(%{author_uri: author.uri, place_uri: place.uri})
    companion(checkin, ctx.viewer)

    assert {:ok, found} = Reader.get_entry(checkin.id, ctx.viewer)
    assert {found.author.id, found.place.id} == {author.id, place.id}
    assert [%{person: %{id: companion_id}}] = found.companions
    assert companion_id == ctx.viewer.person.id
    assert {found.entry_images, found.entry_places, found.tags} == {[], [], []}

    note = comment_fixture(ctx.viewer, checkin)
    assert {:ok, %{type: :note, tags: [], companions: []}} = Reader.get_entry(note.id, ctx.viewer)
  end

  test "get_entry/2 loads places, photos by position and tags by name", ctx do
    post = post_fixture()
    place = place_fixture()

    Repo.insert!(%EntryPlace{
      id: Base58Id.autogenerate(),
      entry_uri: post.uri,
      place_uri: place.uri
    })

    [second, first] =
      for position <- [1, 0] do
        image = image_fixture()
        entry_image_fixture(%{entry_id: post.id, image_id: image.id, position: position})
        image.id
      end

    for name <- ["beta", "Alpha"], do: entry_tag_fixture(post, tag_fixture(%{name: name}))

    assert {:ok, found} = Reader.get_entry(post.id, ctx.viewer)
    assert Enum.map(found.entry_places, & &1.place.id) == [place.id]
    assert Enum.map(found.entry_images, & &1.image.id) == [first, second]
    assert Enum.map(found.tags, & &1.name) == ["Alpha", "beta"]
  end

  describe "get_replies/2" do
    defp rows(entry, scope) do
      {:ok, rows} = Reader.get_replies(entry.id, scope)
      Enum.map(rows, &{&1.note.id, &1.depth, &1.in_reply_to_id})
    end

    # Fixtures publish in the same second, and siblings run oldest first.
    defp dated(note, seconds) do
      note
      |> Ecto.Changeset.change(published_at_utc: DateTime.add(@at, seconds))
      |> Repo.update!()
    end

    test "is the conversation depth-first, each row naming the one it replies to", ctx do
      post = post_fixture()
      a = ctx.viewer |> comment_fixture(post) |> dated(1)
      b = ctx.viewer |> comment_fixture(post) |> dated(2)
      a1 = ctx.author |> reply_fixture(a) |> dated(3)
      a1x = ctx.viewer |> reply_fixture(a1) |> dated(4)

      assert rows(post, ctx.viewer) ==
               [{a.id, 0, post.id}, {a1.id, 1, a.id}, {a1x.id, 2, a1.id}, {b.id, 0, post.id}]

      assert rows(a, ctx.viewer) == [{a1.id, 0, a.id}, {a1x.id, 1, a1.id}]
      assert rows(b, ctx.viewer) == []
    end

    test "keeps a deleted reply in its place", ctx do
      post = post_fixture()
      gone = comment_fixture(ctx.author, post)
      reply = reply_fixture(ctx.viewer, gone)
      {:ok, _} = Entries.tombstone_entry(gone)

      assert {:ok, [%{note: %{tombstoned_at: %DateTime{}}}, %{note: %{tombstoned_at: nil}}]} =
               Reader.get_replies(post.id, ctx.viewer)

      assert rows(post, ctx.viewer) == [{gone.id, 0, post.id}, {reply.id, 1, gone.id}]
    end

    test "a reply to something not listed names nothing", ctx do
      post = post_fixture()
      elsewhere = post_fixture()

      for parent <- ["https://elsewhere.example/missing", elsewhere.uri] do
        note = remote_note_fixture(%{context: post.context, in_reply_to_uri: parent})
        assert {note.id, 0, nil} in rows(post, ctx.viewer)
      end
    end

    test "works under a remote note with no thread", ctx do
      top = remote_note_fixture()
      reply = remote_note_fixture(%{in_reply_to_uri: top.uri})
      below = remote_note_fixture(%{in_reply_to_uri: reply.uri})

      assert rows(top, ctx.viewer) == [{reply.id, 0, top.id}, {below.id, 1, reply.id}]
    end
  end
end
