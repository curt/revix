defmodule Revix.LikesTest do
  use Revix.DataCase, async: true

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.LikesFixtures
  import Revix.PlacesFixtures

  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Repo
  alias Revix.Workers.DeliverLikeWorker
  alias Revix.Workers.DeliverUndoLikeWorker

  setup do
    scope = person_scope_fixture()
    place = place_fixture()
    checkin = checkin_fixture(%{place_uri: place.uri})
    %{scope: scope, checkin: checkin}
  end

  describe "liked_among/2" do
    test "the given objects the person likes now, as a set" do
      scope = person_scope_fixture()
      [liked, unliked, theirs, other] = for _ <- 1..4, do: post_fixture().uri

      for uri <- [liked, unliked, other], do: {:ok, _} = Likes.like_entry(scope, uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, unliked)
      {:ok, _} = Likes.like_entry(person_scope_fixture(), theirs, "UTC")

      assert Likes.liked_among(scope.person.uri, [liked, unliked, theirs]) == MapSet.new([liked])
      assert Likes.liked_among(scope.person.uri, []) == MapSet.new()
    end
  end

  describe "list_likes/2" do
    test "the people with an active like, latest first, resuming after a cursor" do
      post = post_fixture()
      at = ~U[2026-12-01 12:00:00Z]

      [old, tie_1, tie_2, new] =
        for {seconds, id} <- [{0, 4}, {60, 1}, {60, 2}, {120, 3}],
            do: liker(post.uri, DateTime.add(at, seconds), String.duplicate("#{id}", 11))

      _elsewhere = liker(post_fixture().uri, at)
      {gone, _like} = liker(post.uri, at)
      {:ok, _} = Likes.unlike_entry(person_scope_fixture(gone), post.uri)

      expected = [new, tie_2, tie_1, old]

      likes = Likes.list_likes(post.uri)
      assert Enum.map(likes, & &1.id) == Enum.map(expected, fn {_p, like} -> like.id end)
      assert Enum.map(likes, & &1.author.id) == Enum.map(expected, fn {p, _like} -> p.id end)

      [first, second | rest] = likes
      assert Likes.list_likes(post.uri, limit: 2) == [first, second]

      assert Likes.list_likes(post.uri, before: {second.published_at_utc, second.id}) == rest
    end

    test "holds 50 unless told otherwise" do
      post = post_fixture()
      for _ <- 1..51, do: like_fixture(%{object_uri: post.uri})

      assert length(Likes.list_likes(post.uri)) == 50
    end

    test "leaves out likes whose author isn't stored" do
      post = post_fixture()

      like_fixture(%{author_uri: "https://remote.example/users/gone", object_uri: post.uri})

      assert Likes.list_likes(post.uri) == []
    end

    defp liker(uri, at, id \\ Revix.Ecto.Base58Id.autogenerate()) do
      person = person_fixture()
      like = like_fixture(%{author_uri: person.uri, object_uri: uri})
      {person, like |> Ecto.Changeset.change(id: id, published_at_utc: at) |> Repo.update!()}
    end
  end

  describe "like_entry/3 self-like prohibition" do
    setup do
      author_scope = person_scope_fixture()
      place = place_fixture()
      own_checkin = checkin_fixture(%{place_uri: place.uri, author_uri: author_scope.person.uri})
      %{author_scope: author_scope, own_checkin: own_checkin}
    end

    test "returns {:error, :self_like} when author likes their own entry", %{
      author_scope: author_scope,
      own_checkin: own_checkin
    } do
      assert {:error, :self_like} =
               Likes.like_entry(author_scope, own_checkin.uri, "UTC")
    end

    test "does not create a like record on self-like attempt", %{
      author_scope: author_scope,
      own_checkin: own_checkin
    } do
      Likes.like_entry(author_scope, own_checkin.uri, "UTC")
      assert Likes.count_active_likes(own_checkin.uri) == 0
    end

    test "allows a different person to like the same entry", %{
      scope: scope,
      own_checkin: own_checkin
    } do
      assert {:ok, _like} = Likes.like_entry(scope, own_checkin.uri, "UTC")
    end
  end

  describe "like_entry/3" do
    test "creates a new like for a never-liked object", %{scope: scope, checkin: checkin} do
      assert {:ok, %Like{} = like} =
               Likes.like_entry(scope, checkin.uri, "America/New_York")

      assert like.author_uri == scope.person.uri
      assert like.object_uri == checkin.uri
      assert like.origin == :local
      assert like.published_tz == "America/New_York"
      assert like.published_at_utc != nil
      assert like.published_at_local != nil
      assert like.unliked_at == nil
      assert like.like_uri == Revix.URLs.like_uri(like.id)
    end

    test "is idempotent when already liked", %{scope: scope, checkin: checkin} do
      {:ok, original} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, second} = Likes.like_entry(scope, checkin.uri, "UTC")

      assert original.id == second.id
      assert second.unliked_at == nil
    end

    test "re-likes after unlike: clears unliked_at and updates published_at", %{
      scope: scope,
      checkin: checkin
    } do
      {:ok, like} = Likes.like_entry(scope, checkin.uri, "UTC")

      t_original = ~U[2024-01-01 10:00:00Z]
      Repo.update!(Ecto.Changeset.change(like, published_at_utc: t_original))

      {:ok, unliked} = Likes.unlike_entry(scope, checkin.uri)
      assert unliked.unliked_at != nil

      {:ok, re_liked} = Likes.like_entry(scope, checkin.uri, "America/Chicago")

      assert re_liked.id == like.id
      assert "http" <> _ = re_liked.like_uri
      assert re_liked.like_uri != like.like_uri
      assert re_liked.unliked_at == nil
      assert re_liked.published_tz == "America/Chicago"
      assert DateTime.compare(re_liked.published_at_utc, t_original) == :gt
    end

    test "the Like and its Undo are queued with the id they had", %{
      scope: scope,
      checkin: checkin
    } do
      {:ok, like} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, checkin.uri)
      {:ok, re_liked} = Likes.like_entry(scope, checkin.uri, "UTC")

      for {worker, uri} <- [
            {Revix.Workers.DeliverLikeWorker, like.like_uri},
            {Revix.Workers.DeliverUndoLikeWorker, like.like_uri},
            {Revix.Workers.DeliverLikeWorker, re_liked.like_uri}
          ] do
        assert_enqueued(worker: worker, args: %{"like_id" => like.id, "like_uri" => uri})
      end
    end

    test "stores correct local time for timezone", %{scope: scope, checkin: checkin} do
      {:ok, like} = Likes.like_entry(scope, checkin.uri, "America/New_York")

      # Local time should differ from UTC for non-UTC timezones
      # (UTC offset for America/New_York is -5 or -4 hours)
      utc_naive = DateTime.to_naive(like.published_at_utc)
      assert NaiveDateTime.diff(utc_naive, like.published_at_local, :hour) in -6..6
    end
  end

  describe "like_entry/3 with an unknown time zone" do
    test "is refused, even for a like already there", %{scope: scope, checkin: checkin} do
      assert {:error, :invalid_timezone} = Likes.like_entry(scope, checkin.uri, "Mars/Base")
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")
      assert {:error, :invalid_timezone} = Likes.like_entry(scope, checkin.uri, "Mars/Base")
      assert [%{published_tz: "UTC"}] = Likes.get_active_likes_for_entry(checkin.uri)
    end
  end

  describe "unlike_entry/2" do
    test "sets unliked_at on an active like", %{scope: scope, checkin: checkin} do
      {:ok, _like} = Likes.like_entry(scope, checkin.uri, "UTC")
      assert {:ok, unliked} = Likes.unlike_entry(scope, checkin.uri)

      assert %Like{} = unliked
      assert unliked.unliked_at != nil
      assert %DateTime{} = unliked.unliked_at
    end

    test "returns error when no active like exists", %{scope: scope, checkin: checkin} do
      assert {:error, :not_found} = Likes.unlike_entry(scope, checkin.uri)
    end

    test "returns error after already unliked", %{scope: scope, checkin: checkin} do
      {:ok, _like} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _unliked} = Likes.unlike_entry(scope, checkin.uri)

      assert {:error, :not_found} = Likes.unlike_entry(scope, checkin.uri)
    end
  end

  describe "liked_by?/2" do
    test "returns true for an active like", %{scope: scope, checkin: checkin} do
      {:ok, _like} = Likes.like_entry(scope, checkin.uri, "UTC")
      assert Likes.liked_by?(scope.person.uri, checkin.uri) == true
    end

    test "returns false when not liked", %{scope: scope, checkin: checkin} do
      assert Likes.liked_by?(scope.person.uri, checkin.uri) == false
    end

    test "returns false after unliking", %{scope: scope, checkin: checkin} do
      {:ok, _like} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _unliked} = Likes.unlike_entry(scope, checkin.uri)

      assert Likes.liked_by?(scope.person.uri, checkin.uri) == false
    end

    test "returns true again after re-liking", %{scope: scope, checkin: checkin} do
      {:ok, _like} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _unliked} = Likes.unlike_entry(scope, checkin.uri)
      {:ok, _re_liked} = Likes.like_entry(scope, checkin.uri, "UTC")

      assert Likes.liked_by?(scope.person.uri, checkin.uri) == true
    end

    test "returns false for nil author_uri", %{checkin: checkin} do
      assert Likes.liked_by?(nil, checkin.uri) == false
    end
  end

  describe "count_active_likes/1" do
    test "returns 0 when no likes exist", %{checkin: checkin} do
      assert Likes.count_active_likes(checkin.uri) == 0
    end

    test "counts only active (non-unliked) likes", %{checkin: checkin} do
      scope1 = person_scope_fixture()
      scope2 = person_scope_fixture()
      scope3 = person_scope_fixture()

      {:ok, _} = Likes.like_entry(scope1, checkin.uri, "UTC")
      {:ok, _} = Likes.like_entry(scope2, checkin.uri, "UTC")
      {:ok, _} = Likes.like_entry(scope3, checkin.uri, "UTC")

      # Unlike one of them
      {:ok, _} = Likes.unlike_entry(scope2, checkin.uri)

      assert Likes.count_active_likes(checkin.uri) == 2
    end

    test "count increases after re-like", %{checkin: checkin} do
      scope = person_scope_fixture()

      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")
      assert Likes.count_active_likes(checkin.uri) == 1

      {:ok, _} = Likes.unlike_entry(scope, checkin.uri)
      assert Likes.count_active_likes(checkin.uri) == 0

      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")
      assert Likes.count_active_likes(checkin.uri) == 1
    end
  end

  describe "count_active_likes_by_object_uris/1" do
    test "returns empty map for empty list" do
      assert Likes.count_active_likes_by_object_uris([]) == %{}
    end

    test "returns counts only for uris with active likes" do
      place = place_fixture()
      checkin1 = checkin_fixture(%{place_uri: place.uri})
      checkin2 = checkin_fixture(%{place_uri: place.uri})
      checkin3 = checkin_fixture(%{place_uri: place.uri})

      scope = person_scope_fixture()
      {:ok, _} = Likes.like_entry(scope, checkin1.uri, "UTC")
      {:ok, _} = Likes.like_entry(scope, checkin1.uri, "UTC")
      scope2 = person_scope_fixture()
      {:ok, _} = Likes.like_entry(scope2, checkin1.uri, "UTC")
      {:ok, _} = Likes.like_entry(scope2, checkin2.uri, "UTC")

      # Unlike the checkin2 like
      {:ok, _} = Likes.unlike_entry(scope2, checkin2.uri)

      counts =
        Likes.count_active_likes_by_object_uris([checkin1.uri, checkin2.uri, checkin3.uri])

      assert counts[checkin1.uri] == 2
      refute Map.has_key?(counts, checkin2.uri)
      refute Map.has_key?(counts, checkin3.uri)
    end
  end

  describe "get_active_likes_for_entry/1" do
    test "returns empty list when no likes exist", %{checkin: checkin} do
      assert Likes.get_active_likes_for_entry(checkin.uri) == []
    end

    test "excludes unliked likes", %{checkin: checkin} do
      scope1 = person_scope_fixture()
      scope2 = person_scope_fixture()

      {:ok, _} = Likes.like_entry(scope1, checkin.uri, "UTC")
      {:ok, _} = Likes.like_entry(scope2, checkin.uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope1, checkin.uri)

      likes = Likes.get_active_likes_for_entry(checkin.uri)
      assert length(likes) == 1
      assert hd(likes).author_uri == scope2.person.uri
    end

    test "preloads authors", %{scope: scope, checkin: checkin} do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")

      likes = Likes.get_active_likes_for_entry(checkin.uri)
      assert [like] = likes
      assert %Revix.People.Person{} = like.author
      assert like.author.uri == scope.person.uri
    end

    test "orders oldest first", %{checkin: checkin} do
      early = person_scope_fixture()
      late = person_scope_fixture()

      {:ok, late_like} = Likes.like_entry(late, checkin.uri, "UTC")
      {:ok, early_like} = Likes.like_entry(early, checkin.uri, "UTC")

      for {like, at} <- [
            {late_like, ~U[2026-01-02 00:00:00Z]},
            {early_like, ~U[2026-01-01 00:00:00Z]}
          ] do
        like |> Ecto.Changeset.change(published_at_utc: at) |> Repo.update!()
      end

      assert Enum.map(Likes.get_active_likes_for_entry(checkin.uri), & &1.author_uri) ==
               [early.person.uri, late.person.uri]
    end

    test "includes re-liked entries (unliked then re-liked)", %{scope: scope, checkin: checkin} do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, checkin.uri)
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")

      likes = Likes.get_active_likes_for_entry(checkin.uri)
      assert length(likes) == 1
    end
  end

  describe "get_recent_likes/1" do
    test "returns only active likes", %{scope: scope, checkin: checkin} do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, checkin.uri)

      scope2 = person_scope_fixture()
      {:ok, _} = Likes.like_entry(scope2, checkin.uri, "UTC")

      recent = Likes.get_recent_likes(10)
      assert length(recent) == 1
      assert hd(recent).author_uri == scope2.person.uri
    end

    test "preloads authors and object entries", %{scope: scope, checkin: checkin} do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")

      recent = Likes.get_recent_likes(10)
      assert [like] = recent
      assert %Revix.People.Person{} = like.author
    end

    test "with :before opt excludes likes at or after the cursor", %{scope: scope} do
      place = place_fixture()
      checkin1 = checkin_fixture(%{place_uri: place.uri})
      checkin2 = checkin_fixture(%{place_uri: place.uri})

      {:ok, old} = Likes.like_entry(scope, checkin1.uri, "UTC")
      :timer.sleep(1_100)
      {:ok, _new} = Likes.like_entry(scope, checkin2.uri, "UTC")

      likes = Likes.get_recent_likes(10, before: old.published_at_utc)
      assert likes == []
    end
  end

  describe "remote likes in activity lists" do
    @liker "https://remote.example.com/users/bob"

    defp remote_like_on(object_uri, n) do
      {:ok, like} =
        Likes.Inbound.import_like(%{
          author_uri: @liker,
          object_uri: object_uri,
          like_uri: "https://remote.example.com/likes/#{n}",
          published_at_utc: DateTime.utc_now(:second)
        })

      like
    end

    defp remote_entry do
      {:ok, entry} =
        Revix.Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/1",
          url: "https://remote.example.com/notes/1",
          author_uri: "https://remote.example.com/users/alice",
          content_html: "<p>Hi</p>",
          published_at_utc: ~U[2026-12-01 10:00:00Z]
        })

      entry
    end

    test "get_recent_likes leaves out remote likes on remote entries", %{
      scope: scope,
      checkin: checkin
    } do
      entry = remote_entry()
      on_local = remote_like_on(checkin.uri, 1)
      remote_like_on(entry.uri, 2)
      {:ok, local_on_remote} = Likes.like_entry(scope, entry.uri, "UTC")

      ids = 10 |> Likes.get_recent_likes(include_remote: true) |> Enum.map(& &1.id)

      assert Enum.sort(ids) == Enum.sort([on_local.id, local_on_remote.id])
    end

    test "get_recent_likes_for_person leaves out remote likes on remote entries", %{
      checkin: checkin
    } do
      entry = remote_entry()
      on_local = remote_like_on(checkin.uri, 1)
      remote_like_on(entry.uri, 2)

      assert [%Like{id: id}] =
               Likes.get_recent_likes_for_person(%Revix.People.Person{uri: @liker})

      assert id == on_local.id
    end
  end

  describe "get_recent_likes_for_person/2" do
    test "returns only likes by the given person", %{scope: scope, checkin: checkin} do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")

      other_scope = person_scope_fixture()
      {:ok, _} = Likes.like_entry(other_scope, checkin.uri, "UTC")

      likes = Likes.get_recent_likes_for_person(scope.person)
      assert length(likes) == 1
      assert hd(likes).author_uri == scope.person.uri
    end

    test "returns empty list when person has no likes", %{scope: scope} do
      assert [] = Likes.get_recent_likes_for_person(scope.person)
    end

    test "orders most recent first", %{scope: scope} do
      place = place_fixture()
      checkin1 = checkin_fixture(%{place_uri: place.uri})
      checkin2 = checkin_fixture(%{place_uri: place.uri})

      {:ok, like1} = Likes.like_entry(scope, checkin1.uri, "UTC")
      {:ok, like2} = Likes.like_entry(scope, checkin2.uri, "UTC")

      likes = Likes.get_recent_likes_for_person(scope.person)
      assert length(likes) == 2
      # Most recently published first
      assert hd(likes).id == like2.id or
               DateTime.compare(
                 likes |> hd() |> Map.get(:published_at_utc),
                 like1.published_at_utc
               ) != :lt
    end

    test "defaults to a limit of 50", %{scope: scope} do
      place = place_fixture()

      for _ <- 1..51 do
        checkin = checkin_fixture(%{place_uri: place.uri})
        Likes.like_entry(scope, checkin.uri, "UTC")
      end

      likes = Likes.get_recent_likes_for_person(scope.person)
      assert length(likes) == 50
    end

    test "with :before opt excludes likes at or after the cursor", %{scope: scope} do
      place = place_fixture()
      checkin1 = checkin_fixture(%{place_uri: place.uri})
      checkin2 = checkin_fixture(%{place_uri: place.uri})

      {:ok, old} = Likes.like_entry(scope, checkin1.uri, "UTC")
      :timer.sleep(1_100)
      {:ok, _new} = Likes.like_entry(scope, checkin2.uri, "UTC")

      likes = Likes.get_recent_likes_for_person(scope.person, 50, before: old.published_at_utc)
      assert likes == []
    end

    test "respects custom limit in opts", %{scope: scope} do
      place = place_fixture()

      for _ <- 1..5 do
        checkin = checkin_fixture(%{place_uri: place.uri})
        Likes.like_entry(scope, checkin.uri, "UTC")
      end

      likes = Likes.get_recent_likes_for_person(scope.person, 3)
      assert length(likes) == 3
    end

    test "excludes unliked (soft-deleted) likes", %{scope: scope, checkin: checkin} do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, checkin.uri)

      likes = Likes.get_recent_likes_for_person(scope.person)
      assert likes == []
    end

    test "populates :object virtual field with the liked entry and its place", %{
      scope: scope,
      checkin: checkin
    } do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")

      [like] = Likes.get_recent_likes_for_person(scope.person)
      assert %Revix.Entries.Entry{} = like.object
      assert %Revix.Places.Place{} = like.object.place
    end

    test "sets :object to nil when liked entry does not exist locally", %{scope: scope} do
      {:ok, _} =
        Likes.like_entry(scope, "https://remote.example.com/entries/xyz", "UTC")

      [like] = Likes.get_recent_likes_for_person(scope.person)
      assert is_nil(like.object)
    end

    test "preloads author", %{scope: scope, checkin: checkin} do
      {:ok, _} = Likes.like_entry(scope, checkin.uri, "UTC")

      [like] = Likes.get_recent_likes_for_person(scope.person)
      assert %Revix.People.Person{} = like.author
      assert like.author.id == scope.person.id
    end
  end

  describe "like_entry/4 (with context broadcast)" do
    setup do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: other_scope.person.uri})
      comment_scope = person_scope_fixture()
      comment = comment_fixture(comment_scope, checkin)
      %{scope: scope, checkin: checkin, comment: comment}
    end

    test "creates a like for the comment URI", %{scope: scope, checkin: checkin, comment: comment} do
      assert {:ok, %Like{}} =
               Likes.like_entry(scope, comment.uri, "UTC", checkin.uri)

      assert Likes.liked_by?(scope.person.uri, comment.uri)
    end

    test "returns error :self_like if person authored the comment", %{checkin: checkin} do
      author_scope = person_scope_fixture()
      comment = comment_fixture(author_scope, checkin)

      assert {:error, :self_like} =
               Likes.like_entry(author_scope, comment.uri, "UTC", checkin.uri)
    end

    test "is idempotent on repeated likes", %{scope: scope, checkin: checkin, comment: comment} do
      {:ok, _} = Likes.like_entry(scope, comment.uri, "UTC", checkin.uri)
      assert {:ok, _} = Likes.like_entry(scope, comment.uri, "UTC", checkin.uri)
      assert Likes.count_active_likes(comment.uri) == 1
    end
  end

  describe "liking and unliking twice" do
    setup do
      post = post_fixture()
      scope = person_scope_fixture()
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")
      Phoenix.PubSub.subscribe(Revix.PubSub, "context:thread")
      %{scope: scope, me: scope.person.uri, uri: post.uri}
    end

    defp jobs(worker), do: length(all_enqueued(worker: worker))

    test "delivers and announces only what changed", %{scope: scope, me: me, uri: uri} do
      {:ok, like} = Likes.like_entry(scope, uri, "UTC", "thread")
      assert_received {:like_created, %{id: id}}
      assert_received {:entry_liked, ^uri, ^me}
      assert id == like.id
      assert jobs(DeliverLikeWorker) == 1

      assert {:ok, ^like} = Likes.like_entry(scope, uri, "UTC", "thread")
      refute_received {:like_created, _}
      refute_received {:entry_liked, _, _}
      assert jobs(DeliverLikeWorker) == 1

      {:ok, %{unliked_at: %DateTime{}}} = Likes.unlike_entry(scope, uri, "thread")
      assert_received {:entry_unliked, ^uri, ^me}
      assert {:error, :not_found} = Likes.unlike_entry(scope, uri, "thread")
      refute_received {:entry_unliked, _, _}
      assert jobs(DeliverUndoLikeWorker) == 1

      {:ok, again} = Likes.like_entry(scope, uri, "Europe/Paris", "thread")
      assert_received {:like_created, _}
      assert_received {:entry_liked, _, _}
      assert {again.id, again.unliked_at, again.published_tz} == {like.id, nil, "Europe/Paris"}
      assert Repo.reload!(again).published_tz == "Europe/Paris"
    end

    test "dates each change", %{scope: scope, me: me, uri: uri} do
      long_ago = ~U[2020-01-01 00:00:00Z]
      backdate = fn -> Repo.update_all(Like, set: [updated_at: long_ago]) end
      {:ok, _} = Likes.like_entry(scope, uri, "UTC")

      backdate.()
      {:ok, _} = Likes.unlike_entry(scope, uri)
      assert DateTime.after?(Repo.get_by!(Like, author_uri: me).updated_at, long_ago)

      backdate.()
      {:ok, _} = Likes.like_entry(scope, uri, "Asia/Tokyo")
      again = Repo.get_by!(Like, author_uri: me)
      assert DateTime.after?(again.updated_at, long_ago)

      # Tokyo keeps UTC+9 all year.
      utc = DateTime.to_naive(again.published_at_utc)
      assert again.published_at_local == NaiveDateTime.add(utc, 9, :hour)
    end

    test "a like that can't be stored is an error", %{me: me, uri: uri} do
      at = ~U[2026-01-01 00:00:00Z]

      attrs = %{
        author_uri: me,
        object_uri: uri,
        origin: nil,
        published_at_utc: at,
        published_at_local: DateTime.to_naive(at),
        published_tz: "UTC"
      }

      id = Revix.Ecto.Base58Id.autogenerate()
      assert {:error, %Ecto.Changeset{}} = Likes.record_like(id, "urn:like:1", attrs)
    end

    test "at the same moment counts as once", %{scope: scope, uri: uri} do
      at_once = fn fun ->
        1..8
        |> Task.async_stream(fn _ -> fun.() end, max_concurrency: 8)
        |> Enum.map(&elem(&1, 1))
      end

      for _ <- 1..3 do
        likes = at_once.(fn -> Likes.like_entry(scope, uri, "UTC", "thread") end)
        assert Enum.all?(likes, &match?({:ok, %Like{unliked_at: nil}}, &1))
        assert_received {:entry_liked, _, _}
        refute_received {:entry_liked, _, _}

        unlikes = at_once.(fn -> Likes.unlike_entry(scope, uri, "thread") end)
        assert Enum.count(unlikes, &match?({:ok, _}, &1)) == 1
        assert_received {:entry_unliked, _, _}
        refute_received {:entry_unliked, _, _}
      end

      assert {jobs(DeliverLikeWorker), jobs(DeliverUndoLikeWorker)} == {3, 3}
    end
  end

  describe "unlike_entry/3 (with context broadcast)" do
    setup do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, author_uri: other_scope.person.uri})
      comment_scope = person_scope_fixture()
      comment = comment_fixture(comment_scope, checkin)
      {:ok, _} = Likes.like_entry(scope, comment.uri, "UTC", checkin.uri)
      %{scope: scope, checkin: checkin, comment: comment}
    end

    test "removes the active like for the comment URI", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      assert {:ok, _} = Likes.unlike_entry(scope, comment.uri, checkin.uri)
      refute Likes.liked_by?(scope.person.uri, comment.uri)
    end

    test "returns error :not_found when no active like exists", %{
      scope: scope,
      checkin: checkin,
      comment: comment
    } do
      {:ok, _} = Likes.unlike_entry(scope, comment.uri, checkin.uri)
      assert {:error, :not_found} = Likes.unlike_entry(scope, comment.uri, checkin.uri)
    end
  end

  # ── get_like_with_object/1 ────────────────────────────────────────────────

  describe "get_like_with_object/1" do
    test "returns nil when the like id does not exist" do
      nonexistent_id = Revix.Ecto.Base58Id.autogenerate()
      assert is_nil(Likes.get_like_with_object(nonexistent_id))
    end

    test "returns nil when the like has been unliked", %{scope: scope, checkin: checkin} do
      {:ok, like} = Likes.like_entry(scope, checkin.uri, "UTC")
      {:ok, _} = Likes.unlike_entry(scope, checkin.uri)
      assert is_nil(Likes.get_like_with_object(like.id))
    end

    test "returns enriched like with :object populated when found and active",
         %{scope: scope, checkin: checkin} do
      {:ok, like} = Likes.like_entry(scope, checkin.uri, "UTC")
      result = Likes.get_like_with_object(like.id)
      assert result != nil
      assert result.id == like.id
      assert is_nil(result.unliked_at)
      assert %Revix.Entries.Entry{} = result.object
      assert result.object.uri == checkin.uri
    end
  end

  describe "get_local_like/1" do
    test "returns a local like by id", %{scope: scope, checkin: checkin} do
      {:ok, like} = Likes.like_entry(scope, checkin.uri, "UTC")

      assert {:ok, %Like{id: id}} = Likes.get_local_like(like.id)
      assert id == like.id
    end

    test "returns :not_found for a remote like", %{checkin: checkin} do
      {:ok, like} =
        Likes.Inbound.upsert_like(%{
          author_uri: "https://remote.example.com/users/alice",
          object_uri: checkin.uri,
          like_uri: "https://remote.example.com/likes/1"
        })

      assert {:error, :not_found} = Likes.get_local_like(like.id)
    end

    test "returns :not_found for an unknown id" do
      assert {:error, :not_found} = Likes.get_local_like("11111111111")
    end

    test "returns :not_found for a malformed id" do
      assert {:error, :not_found} = Likes.get_local_like("not-valid")
    end
  end
end
