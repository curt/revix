defmodule Revix.Entries.TimelineTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.FollowsFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.QueryCounter

  alias Revix.Entries.Timeline
  alias Revix.EntryPeople.EntryPerson

  @at ~U[2026-12-01 12:00:00Z]

  setup do
    scope = person_scope_fixture()
    friend = person_fixture()
    follow_fixture(scope.person.uri, friend.uri)
    %{scope: scope, me: scope.person.uri, friend: friend.uri}
  end

  defp ids(entries), do: Enum.map(entries, & &1.id)
  defp seen(scope), do: scope |> Timeline.list() |> ids() |> Enum.sort()
  defp ids_of(entries), do: entries |> ids() |> Enum.sort()

  defp companion(entry, person_uri, type \\ :companion) do
    Repo.insert!(%EntryPerson{
      id: Revix.Ecto.Base58Id.autogenerate(),
      entry_uri: entry.uri,
      person_uri: person_uri,
      type: type,
      origin: :local
    })
  end

  describe "list/2 holds" do
    test "check-ins, posts and top-level remote notes, yours and those you follow", ctx do
      alice = "https://remote.example/users/alice"
      follow_fixture(ctx.me, alice)

      shown = [
        checkin_fixture(%{author_uri: ctx.friend}),
        post_fixture(%{author_uri: ctx.friend}),
        checkin_fixture(%{author_uri: ctx.me}),
        post_fixture(%{author_uri: ctx.me}),
        remote_note_fixture(),
        checkin_fixture(%{author_uri: alice, origin: :remote})
      ]

      # Nobody follows these authors.
      post_fixture()
      checkin_fixture()
      remote_note_fixture(%{author_uri: "https://remote.example/users/bob"})

      assert seen(ctx.scope) == ids_of(shown)
    end

    test "no drafts, not even yours", ctx do
      draft_post_fixture(%{author_uri: ctx.me})
      draft_post_fixture(%{author_uri: ctx.friend})

      assert seen(ctx.scope) == []
    end

    test "no deleted entries", ctx do
      post_fixture(%{author_uri: ctx.friend, tombstoned_at: @at})
      checkin_fixture(%{author_uri: ctx.me, tombstoned_at: @at})

      assert seen(ctx.scope) == []
    end

    test "no replies, local or remote", ctx do
      post = post_fixture()
      comment_fixture(ctx.scope, post)
      follow_fixture(ctx.me, "https://remote.example/users/alice")
      remote_note_fixture(%{in_reply_to_uri: post.uri})
      remote_note_fixture(%{in_reply_to_uri: "https://elsewhere.example/never-fetched"})

      assert seen(ctx.scope) == []
    end

    test "no events, and no local notes even without a parent", ctx do
      checkin_fixture(%{author_uri: ctx.friend, type: :event})
      checkin_fixture(%{author_uri: ctx.friend, type: :event, origin: :remote})
      remote_note_fixture(%{author_uri: ctx.friend, origin: :local})

      assert seen(ctx.scope) == []
    end
  end

  describe "list/2 counts only accepted, active follows" do
    test "not a pending or ended one, or a follow the other way", ctx do
      [pending, ended, follower] = for _ <- 1..3, do: person_fixture().uri
      follow_fixture(ctx.me, pending, %{accepted_at: nil})
      follow_fixture(ctx.me, ended, %{unfollowed_at: @at})
      follow_fixture(follower, ctx.me)

      for uri <- [pending, ended, follower], do: post_fixture(%{author_uri: uri})

      assert seen(ctx.scope) == []
    end
  end

  describe "list/2 by visibility" do
    test "from someone you follow: all but private", ctx do
      [public, instance, followers, _private] =
        for v <- [:public, :instance, :followers, :private],
            do: post_fixture(%{author_uri: ctx.friend, visibility: v})

      assert seen(ctx.scope) == ids_of([public, instance, followers])
    end

    test "a private entry shows to its author and to companions who follow the author", ctx do
      mine = post_fixture(%{author_uri: ctx.me, visibility: :private})
      with_me = checkin_fixture(%{author_uri: ctx.friend, visibility: :private})
      companion(with_me, ctx.me)

      assert seen(ctx.scope) == ids_of([mine, with_me])
    end

    test "being a companion of someone you don't follow adds nothing", ctx do
      companion(checkin_fixture(%{visibility: :private}), ctx.me)

      assert seen(ctx.scope) == []
    end

    test "hidden entries don't shorten a page", ctx do
      old =
        for n <- 1..2,
            do: post_fixture(%{author_uri: ctx.friend, published_at_utc: DateTime.add(@at, -n)})

      for n <- 1..3 do
        post_fixture(%{
          author_uri: ctx.friend,
          visibility: :private,
          published_at_utc: DateTime.add(@at, n)
        })
      end

      assert ctx.scope |> Timeline.list(limit: 2) |> ids() == ids(old)
    end
  end

  describe "list/2 pages" do
    test "newest published first whatever the visit time, ties by id", ctx do
      late_visit =
        checkin_fixture(%{
          author_uri: ctx.friend,
          published_at_utc: @at,
          starts_at_utc: DateTime.add(@at, 9, :day)
        })

      ties = ~w(22222222222 33333333333 11111111111)

      for id <- ties do
        at = DateTime.add(@at, 60)
        post_fixture(%{id: id, author_uri: ctx.friend, published_at_utc: at})
      end

      assert ctx.scope |> Timeline.list() |> ids() ==
               ~w(33333333333 22222222222 11111111111) ++ [late_visit.id]
    end

    test "resume strictly after a cursor, even among ties", ctx do
      for _ <- 1..3, do: post_fixture(%{author_uri: ctx.friend, published_at_utc: @at})
      post_fixture(%{author_uri: ctx.friend, published_at_utc: DateTime.add(@at, -1)})

      [first, second | rest] = Timeline.list(ctx.scope)

      assert ctx.scope |> Timeline.list(limit: 2) |> ids() == ids([first, second])
      assert ctx.scope |> Timeline.list(before: {@at, second.id}) |> ids() == ids(rest)
    end

    test "hold 50 unless told otherwise", ctx do
      for _ <- 1..51, do: post_fixture(%{author_uri: ctx.me})

      assert length(Timeline.list(ctx.scope)) == 50
    end
  end

  test "entries come loaded for display, in as many queries for five as for one", ctx do
    place = place_fixture()

    add = fn ->
      checkin = checkin_fixture(%{author_uri: ctx.friend, place_uri: place.uri})
      companion(checkin, ctx.me)
      post_fixture(%{author_uri: ctx.friend})
    end

    add.()
    one = count_queries(fn -> Timeline.list(ctx.scope) end)
    for _ <- 1..4, do: add.()
    assert count_queries(fn -> Timeline.list(ctx.scope) end) == one

    checkin = ctx.scope |> Timeline.list() |> Enum.find(&(&1.type == :checkin))
    assert checkin.author.uri == ctx.friend
    assert checkin.place.id == place.id
    assert [%{person: %{uri: uri}}] = checkin.companions
    assert uri == ctx.me
    assert {checkin.entry_images, checkin.entry_places, checkin.tags} == {[], [], []}
  end
end
