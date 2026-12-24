defmodule Revix.ActivityFeedTest do
  use Revix.DataCase, async: true

  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures
  import Revix.LikesFixtures

  import Ecto.Query, only: [from: 2]

  alias Revix.ActivityFeed
  alias Revix.Entries
  alias Revix.People.Scope

  defp create_comment(scope, checkin, attrs) do
    uri_fn = fn id -> "https://example.com/notes/#{id}" end

    {:ok, comment} =
      Entries.Notes.create_reply(
        scope,
        checkin,
        Map.merge(%{"published_tz" => "UTC"}, attrs),
        uri_fn,
        uri_fn
      )

    comment
  end

  defp create_reply(scope, comment, attrs) do
    uri_fn = fn id -> "https://example.com/notes/#{id}" end

    {:ok, reply} =
      Entries.Notes.create_reply(
        scope,
        comment,
        Map.merge(%{"published_tz" => "UTC"}, attrs),
        uri_fn,
        uri_fn
      )

    reply
  end

  # ── group_activities/1 ────────────────────────────────────────────────────

  describe "group_activities/1" do
    test "returns empty list for empty input" do
      assert ActivityFeed.group_activities([]) == []
    end

    test "passes through checkins unchanged" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      activities = [{:checkin, checkin}]
      grouped = ActivityFeed.group_activities(activities)

      assert [{:checkin, ^checkin}] = grouped
    end

    test "passes through each like as its own entry" do
      like = like_fixture(%{object_uri: "https://example.com/entries/abc"})
      grouped = ActivityFeed.group_activities([{:like, like}])

      assert [{:like, ^like}] = grouped
    end

    test "keeps two likes on the same object as two separate entries" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      person1 = person_fixture()
      person2 = person_fixture()
      like1 = like_fixture(%{author_uri: person1.uri, object_uri: checkin.uri})
      like2 = like_fixture(%{author_uri: person2.uri, object_uri: checkin.uri})

      grouped = ActivityFeed.group_activities([{:like, like1}, {:like, like2}])

      assert length(grouped) == 2
      assert Enum.all?(grouped, fn {type, _} -> type == :like end)
    end

    test "passes through each comment as its own entry" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "Hello"})

      grouped = ActivityFeed.group_activities([{:comment, comment}])

      assert [{:comment, ^comment}] = grouped
    end

    test "keeps two comments on the same checkin as two separate entries" do
      scope1 = person_scope_fixture()
      scope2 = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment1 = create_comment(scope1, checkin, %{"content" => "First"})
      comment2 = create_comment(scope2, checkin, %{"content" => "Second"})

      grouped = ActivityFeed.group_activities([{:comment, comment1}, {:comment, comment2}])

      assert length(grouped) == 2
      assert Enum.all?(grouped, fn {type, _} -> type == :comment end)
    end

    test "a reply-to-comment appears alongside the original comment, not merged" do
      scope1 = person_scope_fixture()
      scope2 = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope1, checkin, %{"content" => "Top comment"})
      reply = create_reply(scope2, comment, %{"content" => "A reply"})

      {activities, _has_more} = ActivityFeed.build_feed_activities(scope1, nil, 50)
      comment_ids = for {:comment, c} <- activities, do: c.id

      assert comment.id in comment_ids
      assert reply.id in comment_ids
    end

    test "sorts mixed activities by timestamp descending" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      like1 = like_fixture(%{object_uri: checkin.uri})
      :timer.sleep(1_100)
      like2 = like_fixture(%{object_uri: checkin.uri})
      comment1 = create_comment(scope, checkin, %{"content" => "Hello"})

      activities = [
        {:checkin, checkin},
        {:like, like1},
        {:like, like2},
        {:comment, comment1}
      ]

      grouped = ActivityFeed.group_activities(activities)

      # Every activity passes through — no merging into synthetic rows.
      assert length(grouped) == 4
      timestamps = Enum.map(grouped, &ActivityFeed.activity_timestamp/1)
      assert timestamps == Enum.sort(timestamps, {:desc, DateTime})
    end
  end

  # ── build_feed_activities/2 ───────────────────────────────────────────────

  describe "build_feed_activities/2" do
    test "includes local checkins for unauthenticated scope" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      checkin_ids = for {:checkin, c} <- activities, do: c.id
      assert checkin.id in checkin_ids
    end

    test "hides remote likes for unauthenticated scope" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, _} =
        Revix.Likes.Inbound.upsert_like(%{
          author_uri: "https://remote.example/users/alice",
          object_uri: checkin.uri,
          like_uri: "https://remote.example/likes/1"
        })

      activities = ActivityFeed.build_feed_activities(nil, 50)
      likes = for {:like, l} <- activities, do: l
      assert likes == []
    end

    test "includes remote likes for authenticated scope" do
      person = person_fixture()
      scope = Scope.for_person(person)
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      {:ok, _} =
        Revix.Likes.Inbound.upsert_like(%{
          author_uri: "https://remote.example/users/bob",
          object_uri: checkin.uri,
          like_uri: "https://remote.example/likes/2"
        })

      activities = ActivityFeed.build_feed_activities(scope, nil, 50) |> elem(0)
      assert Enum.any?(activities, fn {type, _} -> type == :like end)
    end

    test "excludes all comments for unauthenticated scope (including top-level)" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "Top comment"})
      _reply = create_reply(scope, comment, %{"content" => "A reply"})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      comments = for {:comment, c} <- activities, do: c
      assert comments == []
    end

    test "includes replies for authenticated scope as their own entries" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "Top comment"})
      reply = create_reply(scope, comment, %{"content" => "A reply"})

      activities = ActivityFeed.build_feed_activities(scope, nil, 50) |> elem(0)
      comment_ids = for {:comment, c} <- activities, do: c.id
      assert comment.id in comment_ids
      assert reply.id in comment_ids
    end

    test "includes each local like on the same object as its own entry" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})

      person1 = person_fixture()
      person2 = person_fixture()
      like_fixture(%{author_uri: person1.uri, object_uri: checkin.uri})
      like_fixture(%{author_uri: person2.uri, object_uri: checkin.uri})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      likes = for {:like, l} <- activities, l.object_uri == checkin.uri, do: l

      assert length(likes) == 2
    end

    test "includes each comment on the same checkin as its own entry (authenticated)" do
      scope1 = person_scope_fixture()
      scope2 = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      create_comment(scope1, checkin, %{"content" => "First"})
      create_comment(scope2, checkin, %{"content" => "Second"})

      activities = ActivityFeed.build_feed_activities(scope1, nil, 50) |> elem(0)

      comments = for {:comment, c} <- activities, c.in_reply_to_uri == checkin.uri, do: c

      assert length(comments) == 2
    end

    test "includes posts for the home feed" do
      post = post_fixture()

      activities = ActivityFeed.build_feed_activities(nil, 50)
      post_ids = for {:post, p} <- activities, do: p.id
      assert post.id in post_ids
    end
  end

  # ── build_feed_activities/2 — unauthenticated filtering ──────────────────

  describe "build_feed_activities/2 — unauthenticated filtering" do
    test "excludes all comments for unauthenticated scope" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      create_comment(scope, checkin, %{"content" => "top level"})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      assert Enum.all?(activities, fn {type, _} -> type != :comment end)
    end

    test "excludes likes on notes for unauthenticated scope" do
      scope = person_scope_fixture()
      liker = person_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "a comment"})
      like_fixture(%{author_uri: liker.uri, object_uri: comment.uri})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      likes = for {:like, l} <- activities, do: l
      assert likes == []
    end

    test "includes likes on checkins for unauthenticated scope" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      like_fixture(%{object_uri: checkin.uri})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      likes = for {:like, l} <- activities, do: l
      assert length(likes) == 1
    end

    test "includes comments and note-likes for authenticated scope" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "a comment"})
      like_fixture(%{object_uri: comment.uri})

      activities = ActivityFeed.build_feed_activities(scope, nil, 50) |> elem(0)
      assert Enum.any?(activities, fn {type, _} -> type == :comment end)
      assert Enum.any?(activities, fn {type, _} -> type == :like end)
    end

    test "like on a note-like has :object pointing to the comment" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "a comment"})
      like_fixture(%{object_uri: comment.uri})

      activities = ActivityFeed.build_feed_activities(scope, nil, 50) |> elem(0)
      likes = for {:like, l} <- activities, do: l
      assert length(likes) == 1
      like = hd(likes)
      assert like.object != nil
      assert like.object.id == comment.id
    end

    test "like on a checkin has :object pointing to the checkin" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      like_fixture(%{object_uri: checkin.uri})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      likes = for {:like, l} <- activities, do: l
      assert length(likes) == 1
      assert hd(likes).object.id == checkin.id
    end
  end

  # ── build_person_activities/3 — unauthenticated filtering ────────────────

  describe "build_person_activities/3 — unauthenticated filtering" do
    test "excludes all comments for unauthenticated scope" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      create_comment(scope, checkin, %{"content" => "top level"})

      activities = ActivityFeed.build_person_activities(scope.person, nil, 50)
      assert Enum.all?(activities, fn {type, _} -> type != :comment end)
    end

    test "excludes likes on notes for unauthenticated scope" do
      scope = person_scope_fixture()
      liker = person_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "a comment"})
      like_fixture(%{author_uri: liker.uri, object_uri: comment.uri})

      activities = ActivityFeed.build_person_activities(scope.person, nil, 50)
      likes = for {:like, l} <- activities, do: l
      assert likes == []
    end

    test "includes comments and note-likes for authenticated scope" do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      _comment = create_comment(scope, checkin, %{"content" => "my comment"})
      other_comment = create_comment(other_scope, checkin, %{"content" => "other comment"})
      like_fixture(%{author_uri: scope.person.uri, object_uri: other_comment.uri})

      activities = ActivityFeed.build_person_activities(scope.person, scope, nil, 50) |> elem(0)
      assert Enum.any?(activities, fn {type, _} -> type == :comment end)
      assert Enum.any?(activities, fn {type, _} -> type == :like end)
    end

    test "includes posts for the unauthenticated person feed" do
      scope = person_scope_fixture()
      post = post_fixture(%{author_uri: scope.person.uri})

      activities = ActivityFeed.build_person_activities(scope.person, nil, 50)
      post_ids = for {:post, p} <- activities, do: p.id
      assert post.id in post_ids
    end
  end

  # ── comment_root_uri/1 ────────────────────────────────────────────────────

  describe "comment_root_uri/1" do
    test "returns in_reply_to_uri when in_reply_to association is not preloaded" do
      uri = "https://example.com/checkins/abc"
      assert ActivityFeed.comment_root_uri(%{in_reply_to_uri: uri}) == uri
    end

    test "resolves root URI by walking in_reply_to_uri chain for deep replies" do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "level 1"})
      reply = create_reply(other_scope, comment, %{"content" => "level 2"})
      deep_reply = create_reply(scope, reply, %{"content" => "level 3"})

      assert ActivityFeed.comment_root_uri(%{in_reply_to_uri: deep_reply.uri}) == checkin.uri
    end
  end

  # ── comment_root/1 ────────────────────────────────────────────────────────

  describe "comment_root/1" do
    test "returns nil when in_reply_to is nil" do
      assert ActivityFeed.comment_root(%{in_reply_to: nil}) == nil
    end

    test "returns nil for a struct without in_reply_to key (catch-all clause)" do
      assert ActivityFeed.comment_root(%{in_reply_to_uri: "https://example.com/checkins/x"}) ==
               nil
    end
  end

  # ── comment_root/1 — resolves root entry for a note-like's :object ─────────

  describe "comment_root/1 — note-like root entry resolution" do
    test "resolves root entry to the checkin for a note-like" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "hi"})

      like_fixture(%{object_uri: comment.uri})
      [like] = Revix.Likes.get_recent_likes(10, include_remote: true)

      root = ActivityFeed.comment_root(like.object)
      assert root != nil
      assert root.id == checkin.id
    end

    test "returns nil root entry for a checkin-like (object.in_reply_to is nil)" do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      like_fixture(%{object_uri: checkin.uri})
      [like] = Revix.Likes.get_recent_likes(10, include_remote: true)

      assert ActivityFeed.comment_root(like.object) == nil
    end

    test "resolves root entry via context fallback for a deep note-like" do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "level 1"})
      reply = create_reply(other_scope, comment, %{"content" => "level 2"})
      deep_reply = create_reply(scope, reply, %{"content" => "level 3"})

      like_fixture(%{author_uri: other_scope.person.uri, object_uri: deep_reply.uri})
      [like] = Revix.Likes.get_recent_likes(10, include_remote: true)

      root = ActivityFeed.comment_root(like.object)
      assert root != nil
      assert root.id == checkin.id
      assert match?(%Revix.Places.Place{}, root.place)
    end
  end

  # ── activity_timestamp/1 ───────────────────────────────────────────────────

  describe "activity_timestamp/1" do
    test "sorts checkin by published_at_utc when starts_at_utc is nil" do
      earlier = %Revix.Entries.Entry{
        id: "aaa",
        type: :checkin,
        starts_at_utc: nil,
        published_at_utc: ~U[2026-01-01 10:00:00Z],
        published_at_local: ~N[2026-01-01 10:00:00],
        published_tz: "UTC",
        updated_at: ~U[2026-01-01 10:00:00Z]
      }

      later = %Revix.Entries.Entry{
        id: "bbb",
        type: :checkin,
        starts_at_utc: nil,
        published_at_utc: ~U[2026-06-01 10:00:00Z],
        published_at_local: ~N[2026-06-01 10:00:00],
        published_tz: "UTC",
        updated_at: ~U[2026-06-01 10:00:00Z]
      }

      [{:checkin, first} | _] =
        ActivityFeed.group_activities([{:checkin, earlier}, {:checkin, later}])

      assert first.id == "bbb"
    end
  end

  # ── build_person_activities/3 — draft visibility ──────────────────────────

  describe "build_person_activities/3 — draft visibility" do
    test "excludes drafts when scope person does not match the viewed person" do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      _draft = draft_post_fixture(%{author_uri: other_scope.person.uri})

      activities =
        ActivityFeed.build_person_activities(other_scope.person, scope, nil, 50) |> elem(0)

      assert Enum.all?(activities, fn {type, _} -> type != :draft end)
    end

    test "includes drafts when scope person matches the viewed person" do
      scope = person_scope_fixture()
      draft = draft_post_fixture(%{author_uri: scope.person.uri})

      activities = ActivityFeed.build_person_activities(scope.person, scope, nil, 50) |> elem(0)
      draft_ids = for {:draft, d} <- activities, do: d.id
      assert draft.id in draft_ids
    end
  end

  describe "build_person_activities/3" do
    test "only includes activities by the given person" do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      place = place_fixture()
      my_checkin = checkin_fixture(%{place_uri: place.uri, author_uri: scope.person.uri})
      other_checkin = checkin_fixture(%{place_uri: place.uri, author_uri: other_scope.person.uri})

      activities = ActivityFeed.build_person_activities(scope.person, nil, 50)
      checkin_ids = for {:checkin, c} <- activities, do: c.id

      assert my_checkin.id in checkin_ids
      refute other_checkin.id in checkin_ids
    end

    test "only includes posts by the given person" do
      scope = person_scope_fixture()
      other_scope = person_scope_fixture()
      my_post = post_fixture(%{author_uri: scope.person.uri})
      other_post = post_fixture(%{author_uri: other_scope.person.uri})

      activities = ActivityFeed.build_person_activities(scope.person, nil, 50)
      post_ids = for {:post, p} <- activities, do: p.id

      assert my_post.id in post_ids
      refute other_post.id in post_ids
    end

    test "excludes all comments for unauthenticated scope (including top-level)" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "Top comment"})
      _reply = create_reply(scope, comment, %{"content" => "A reply"})

      activities = ActivityFeed.build_person_activities(scope.person, nil, 50)
      comments = for {:comment, c} <- activities, do: c
      assert comments == []
    end

    test "includes replies when scope matches person as their own entries" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      comment = create_comment(scope, checkin, %{"content" => "Top comment"})
      reply = create_reply(scope, comment, %{"content" => "A reply"})

      activities = ActivityFeed.build_person_activities(scope.person, scope, nil, 50) |> elem(0)
      comment_ids = for {:comment, c} <- activities, do: c.id

      assert comment.id in comment_ids
      assert reply.id in comment_ids
    end

    test "includes each like by the person on the same object as its own entry" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin1 = checkin_fixture(%{place_uri: place.uri})
      checkin2 = checkin_fixture(%{place_uri: place.uri})
      like_fixture(%{author_uri: scope.person.uri, object_uri: checkin1.uri})
      like_fixture(%{author_uri: scope.person.uri, object_uri: checkin2.uri})

      activities = ActivityFeed.build_person_activities(scope.person, nil, 50)
      likes = for {:like, l} <- activities, do: l

      assert length(likes) == 2
    end

    test "includes each comment by the person on the same checkin as its own entry" do
      scope = person_scope_fixture()
      place = place_fixture()
      checkin1 = checkin_fixture(%{place_uri: place.uri})
      checkin2 = checkin_fixture(%{place_uri: place.uri})
      create_comment(scope, checkin1, %{"content" => "First on checkin1"})
      create_comment(scope, checkin1, %{"content" => "Second on checkin1"})
      create_comment(scope, checkin2, %{"content" => "Only on checkin2"})

      activities = ActivityFeed.build_person_activities(scope.person, scope, nil, 50) |> elem(0)
      comments = for {:comment, c} <- activities, do: c

      assert length(comments) == 3
      on_checkin1 = Enum.count(comments, &(&1.in_reply_to_uri == checkin1.uri))
      assert on_checkin1 == 2
    end
  end

  # ── build_feed_activities/3 — cursor pagination ───────────────────────────

  describe "build_feed_activities/3 — cursor pagination" do
    defp checkin_at(place, offset_seconds) do
      time = DateTime.add(DateTime.utc_now(:second), offset_seconds, :second)

      checkin_fixture(%{
        place_uri: place.uri,
        starts_at_utc: time,
        published_at_utc: time
      })
    end

    test "first page returns page_size items and has_more true when more exist" do
      place = place_fixture()
      for i <- 1..5, do: checkin_at(place, -i)

      {activities, has_more} = ActivityFeed.build_feed_activities(nil, nil, 3)

      assert length(activities) == 3
      assert has_more == true
    end

    test "second page (cursor from first page) returns the next items with no overlap" do
      place = place_fixture()
      checkins = for i <- 5..1//-1, do: checkin_at(place, -i)
      checkin_ids = Enum.map(checkins, & &1.id) |> MapSet.new()

      {page1, true} = ActivityFeed.build_feed_activities(nil, nil, 3)
      cursor = page1 |> List.last() |> ActivityFeed.activity_timestamp()

      {page2, has_more} = ActivityFeed.build_feed_activities(nil, cursor, 3)

      page1_ids = for {:checkin, c} <- page1, do: c.id
      page2_ids = for {:checkin, c} <- page2, do: c.id

      assert MapSet.disjoint?(MapSet.new(page1_ids), MapSet.new(page2_ids))
      assert length(page2_ids) == 2
      assert has_more == false
      assert MapSet.new(page1_ids ++ page2_ids) == checkin_ids
    end

    test "has_more is false on the last page" do
      place = place_fixture()
      for i <- 1..2, do: checkin_at(place, -i)

      {activities, has_more} = ActivityFeed.build_feed_activities(nil, nil, 10)

      assert length(activities) == 2
      assert has_more == false
    end

    test "returns empty page and has_more false past the end of data" do
      place = place_fixture()
      checkin_at(place, -1)

      {page1, _} = ActivityFeed.build_feed_activities(nil, nil, 10)
      cursor = page1 |> List.last() |> ActivityFeed.activity_timestamp()

      {activities, has_more} = ActivityFeed.build_feed_activities(nil, cursor, 10)

      assert activities == []
      assert has_more == false
    end

    test "drafts are only included on the first page" do
      scope = person_scope_fixture()
      place = place_fixture()
      draft = draft_post_fixture(%{author_uri: scope.person.uri})
      for i <- 1..3, do: checkin_at(place, -i)

      {page1, true} = ActivityFeed.build_feed_activities(scope, nil, 2)
      cursor = page1 |> List.last() |> ActivityFeed.activity_timestamp()
      {page2, _has_more} = ActivityFeed.build_feed_activities(scope, cursor, 2)

      draft_ids_page1 = for {:draft, d} <- page1, do: d.id
      draft_ids_page2 = for {:draft, d} <- page2, do: d.id

      assert draft.id in draft_ids_page1
      assert draft_ids_page2 == []
    end
  end

  # ── build_person_activities/4 — cursor pagination ─────────────────────────

  describe "build_person_activities/4 — cursor pagination" do
    test "second page returns items older than the cursor with no overlap" do
      scope = person_scope_fixture()
      place = place_fixture()

      checkins =
        for i <- 5..1//-1 do
          time = DateTime.add(DateTime.utc_now(:second), -i, :second)

          checkin_fixture(%{
            place_uri: place.uri,
            author_uri: scope.person.uri,
            starts_at_utc: time,
            published_at_utc: time
          })
        end

      checkin_ids = checkins |> Enum.map(& &1.id) |> MapSet.new()

      {page1, true} = ActivityFeed.build_person_activities(scope.person, nil, nil, 3)
      cursor = page1 |> List.last() |> ActivityFeed.activity_timestamp()

      {page2, has_more} = ActivityFeed.build_person_activities(scope.person, nil, cursor, 3)

      page1_ids = for {:checkin, c} <- page1, do: c.id
      page2_ids = for {:checkin, c} <- page2, do: c.id

      assert MapSet.disjoint?(MapSet.new(page1_ids), MapSet.new(page2_ids))
      assert has_more == false
      assert MapSet.new(page1_ids ++ page2_ids) == checkin_ids
    end

    test "likes hidden from the viewer don't crowd out older visible ones" do
      liker = person_scope_fixture()
      now = DateTime.utc_now(:second)

      like_at = fn entry, seconds_ago ->
        like = like_fixture(%{author_uri: liker.person.uri, object_uri: entry.uri})

        like
        |> Ecto.Changeset.change(published_at_utc: DateTime.add(now, -seconds_ago, :second))
        |> Revix.Repo.update!()
      end

      for i <- 1..4, do: like_at.(post_fixture(%{visibility: :private}), i)
      public = post_fixture(%{visibility: :public})
      like_at.(public, 10)

      for scope <- [nil, person_scope_fixture()] do
        {page, false} = ActivityFeed.build_person_activities(liker.person, scope, nil, 2)
        assert [{:like, %{object_uri: uri}}] = page
        assert uri == public.uri
      end

      {page, _} = ActivityFeed.build_feed_activities(person_scope_fixture(), nil, 2)
      assert public.uri in for({:like, l} <- page, do: l.object_uri)
    end

    test "a like of a public reply is hidden when its conversation root is" do
      author = person_scope_fixture()
      liker = person_scope_fixture()
      root = post_fixture(%{author_uri: author.person.uri, visibility: :followers})
      reply = comment_fixture(author, root)
      like_fixture(%{author_uri: liker.person.uri, object_uri: reply.uri})

      {page, _} =
        ActivityFeed.build_person_activities(liker.person, person_scope_fixture(), nil, 5)

      assert for({:like, l} <- page, do: l) == []
    end

    test "refills past likes that share a timestamp across batches" do
      liker = person_scope_fixture()
      at = DateTime.add(DateTime.utc_now(:second), -60, :second)

      # Ids fix the order within the shared second: hidden likes sort first.
      like_with = fn entry, id ->
        like = like_fixture(%{author_uri: liker.person.uri, object_uri: entry.uri})

        Revix.Repo.update_all(
          from(l in Revix.Likes.Like, where: l.id == ^like.id),
          set: [id: id, published_at_utc: at]
        )
      end

      for i <- 1..4, do: like_with.(post_fixture(%{visibility: :private}), "Zzzzzzzzzz#{i}")
      public = for _ <- 1..2, do: post_fixture()
      Enum.each(Enum.with_index(public, 1), fn {p, i} -> like_with.(p, "Aaaaaaaaaa#{i}") end)

      {page, _} = ActivityFeed.build_person_activities(liker.person, nil, nil, 2)

      assert Enum.sort(for({:like, l} <- page, do: l.object_uri)) ==
               Enum.sort(Enum.map(public, & &1.uri))
    end

    test "refills past comments that share a timestamp across batches" do
      commenter = person_scope_fixture()
      at = DateTime.add(DateTime.utc_now(:second), -60, :second)

      # Ids fix the order within the shared second: hidden comments sort first.
      comment_with = fn root, id ->
        comment = comment_fixture(commenter, root)

        Revix.Repo.update_all(
          from(e in Revix.Entries.Entry, where: e.id == ^comment.id),
          set: [id: id, published_at_utc: at]
        )

        id
      end

      for i <- 1..4, do: comment_with.(post_fixture(%{visibility: :private}), "Zzzzzzzzzz#{i}")
      shown = for i <- 1..2, do: comment_with.(post_fixture(), "Aaaaaaaaaa#{i}")

      {page, _} =
        ActivityFeed.build_person_activities(commenter.person, person_scope_fixture(), nil, 2)

      assert for({:comment, c} <- page, do: c.id) == Enum.reverse(shown)
    end

    test "gives up after five batches of hidden likes" do
      liker = person_scope_fixture()
      now = DateTime.utc_now(:second)

      like_at = fn entry, seconds_ago ->
        like_fixture(%{author_uri: liker.person.uri, object_uri: entry.uri})
        |> Ecto.Changeset.change(published_at_utc: DateTime.add(now, -seconds_ago, :second))
        |> Revix.Repo.update!()
      end

      visible_after = fn hidden ->
        for i <- 1..hidden, do: like_at.(post_fixture(%{visibility: :private}), i)
        public = post_fixture()
        like_at.(public, hidden + 1)
        {page, _} = ActivityFeed.build_person_activities(liker.person, nil, nil, 1)
        result = public.uri in for({:like, l} <- page, do: l.object_uri)
        Revix.Repo.delete_all(Revix.Likes.Like)
        result
      end

      # Page size 1 probes 2 rows per batch: five batches reach the 9th like, not the 11th.
      assert visible_after.(8)
      refute visible_after.(10)
    end

    test "posts are included in paginated pages" do
      scope = person_scope_fixture()
      post = post_fixture(%{author_uri: scope.person.uri})

      {page1, _has_more} = ActivityFeed.build_person_activities(scope.person, nil, nil, 50)
      post_ids = for {:post, p} <- page1, do: p.id
      assert post.id in post_ids
    end

    test "the person's own drafts lead the first page only" do
      scope = person_scope_fixture()
      place = place_fixture()
      draft = draft_post_fixture(%{author_uri: scope.person.uri})

      for i <- 1..3 do
        time = DateTime.add(DateTime.utc_now(:second), -i, :second)

        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: scope.person.uri,
          starts_at_utc: time,
          published_at_utc: time
        })
      end

      {page1, true} = ActivityFeed.build_person_activities(scope.person, scope, nil, 2)
      cursor = page1 |> List.last() |> ActivityFeed.activity_timestamp()
      {page2, _has_more} = ActivityFeed.build_person_activities(scope.person, scope, cursor, 2)

      assert draft.id in for({:draft, d} <- page1, do: d.id)
      assert for({:draft, d} <- page2, do: d.id) == []
    end
  end

  # ── take_page/2 ────────────────────────────────────────────────────────────

  describe "take_page/2" do
    test "splits a probe-sized list into page and has_more" do
      {page, has_more} = ActivityFeed.take_page([1, 2, 3, 4], 3)
      assert page == [1, 2, 3]
      assert has_more == true
    end

    test "has_more is false when the list is exactly page_size" do
      {page, has_more} = ActivityFeed.take_page([1, 2, 3], 3)
      assert page == [1, 2, 3]
      assert has_more == false
    end
  end

  describe "visibility filtering of likes and comments" do
    defp like_uris(activities) do
      for {:like, like} <- activities, do: like.object_uri
    end

    defp comment_uris(activities) do
      for {:comment, c} <- activities, do: c.uri
    end

    test "anonymous feed excludes likes on non-public entries but keeps public ones" do
      place = place_fixture()
      public_checkin = checkin_fixture(%{place_uri: place.uri, visibility: :public})
      private_checkin = checkin_fixture(%{place_uri: place.uri, visibility: :private})
      liker = person_fixture()

      like_fixture(%{author_uri: liker.uri, object_uri: public_checkin.uri})
      like_fixture(%{author_uri: liker.uri, object_uri: private_checkin.uri})

      activities = ActivityFeed.build_feed_activities(nil, 50)
      assert public_checkin.uri in like_uris(activities)
      refute private_checkin.uri in like_uris(activities)
    end

    test "authenticated feed hides likes on followers-only entries from non-followers" do
      place = place_fixture()
      author = person_fixture()
      follower = person_fixture()
      other = person_fixture()
      {:ok, _} = Revix.Follows.follow(Scope.for_person(follower), author.uri)

      followers_checkin =
        checkin_fixture(%{place_uri: place.uri, author_uri: author.uri, visibility: :followers})

      liker = person_fixture()
      like_fixture(%{author_uri: liker.uri, object_uri: followers_checkin.uri})

      refute followers_checkin.uri in like_uris(
               ActivityFeed.build_feed_activities(Scope.for_person(other), nil, 50)
               |> elem(0)
             )

      assert followers_checkin.uri in like_uris(
               ActivityFeed.build_feed_activities(Scope.for_person(follower), nil, 50)
               |> elem(0)
             )
    end

    test "authenticated feed excludes comments on non-public entries from non-author viewers" do
      place = place_fixture()
      author = person_fixture()

      private_checkin =
        checkin_fixture(%{place_uri: place.uri, author_uri: author.uri, visibility: :private})

      author_scope = Scope.for_person(author)
      comment = create_comment(author_scope, private_checkin, %{"content" => "hi"})
      other = person_fixture()

      refute comment.uri in comment_uris(
               ActivityFeed.build_feed_activities(Scope.for_person(other), nil, 50)
               |> elem(0)
             )

      assert comment.uri in comment_uris(
               ActivityFeed.build_feed_activities(Scope.for_person(author), nil, 50)
               |> elem(0)
             )
    end

    test "like_visible?/2 and comment_visible?/2 follow the object/root visibility" do
      author = person_fixture()
      private_post = post_fixture(%{author_uri: author.uri, visibility: :private})
      public_post = post_fixture(%{author_uri: author.uri, visibility: :public})
      author_scope = Scope.for_person(author)
      comment = create_comment(author_scope, private_post, %{"content" => "c"})

      refute ActivityFeed.like_visible?(%{object: private_post}, nil)

      refute ActivityFeed.like_visible?(
               %{object: private_post},
               Scope.for_person(person_fixture())
             )

      assert ActivityFeed.like_visible?(%{object: private_post}, author_scope)
      assert ActivityFeed.like_visible?(%{object: public_post}, nil)
      assert ActivityFeed.like_visible?(%{object: nil}, nil)
      refute ActivityFeed.comment_visible?(comment, nil)
      assert ActivityFeed.comment_visible?(comment, author_scope)
    end

    test "like_visible?/2 on a top-level note (no root) falls back to the note's own visibility" do
      author = person_fixture()
      author_scope = Scope.for_person(author)

      note = %Revix.Entries.Entry{
        type: :note,
        in_reply_to_uri: nil,
        visibility: :followers,
        author_uri: author.uri
      }

      refute ActivityFeed.like_visible?(%{object: note}, nil)
      assert ActivityFeed.like_visible?(%{object: note}, author_scope)
    end
  end

  describe "comments on drafts" do
    setup do
      author = person_scope_fixture()
      draft = draft_post_fixture(%{author_uri: author.person.uri})
      %{author: author, comment: draft_comment_fixture(author, draft)}
    end

    defp home_uris(scope),
      do: scope |> ActivityFeed.build_feed_activities(nil, 50) |> elem(0) |> comment_uris()

    defp person_uris(person, scope),
      do:
        person
        |> ActivityFeed.build_person_activities(scope, nil, 50)
        |> elem(0)
        |> comment_uris()

    test "show in the feeds only to the draft's author", %{author: author, comment: comment} do
      other = person_scope_fixture()

      refute comment.uri in home_uris(other)
      refute comment.uri in person_uris(author.person, other)
      refute ActivityFeed.comment_visible?(comment, other)

      assert comment.uri in home_uris(author)
      assert comment.uri in person_uris(author.person, author)
    end

    test "likes of them show only to the draft's author", %{author: author, comment: comment} do
      like_fixture(%{author_uri: person_fixture().uri, object_uri: comment.uri})

      for {scope, shown?} <- [{person_scope_fixture(), false}, {author, true}] do
        {activities, _more?} = ActivityFeed.build_feed_activities(scope, nil, 50)
        assert comment.uri in like_uris(activities) == shown?
      end
    end

    test "a followed remote person's reply to one stays out of the feed", %{comment: comment} do
      viewer = person_scope_fixture()
      bob = "https://remote.example.com/users/bob"
      published = checkin_fixture()

      Repo.insert!(%Revix.Follows.Follow{
        id: Revix.Ecto.Base58Id.autogenerate(),
        uri: "https://example.com/follows/bob",
        follower_uri: viewer.person.uri,
        following_uri: bob,
        origin: :local,
        accepted_at: DateTime.utc_now(:second)
      })

      [hidden, shown] =
        for parent <- [comment, published] do
          checkin_fixture(%{
            type: :note,
            origin: :remote,
            author_uri: bob,
            in_reply_to_uri: parent.uri
          })
        end

      uris = home_uris(viewer)
      refute hidden.uri in uris
      assert shown.uri in uris

      {older, _more?} = ActivityFeed.build_feed_activities(viewer, shown.published_at_utc, 50)
      refute shown.uri in comment_uris(older)
    end

    test "show to nobody once the draft is deleted, nor do likes of them" do
      author = person_scope_fixture()
      comment = draft_comment_fixture(author, deleted_draft_fixture())
      reply = draft_comment_fixture(author, comment)
      like_fixture(%{author_uri: person_fixture().uri, object_uri: comment.uri})

      for scope <- [author, person_scope_fixture()] do
        {activities, _more?} = ActivityFeed.build_feed_activities(scope, nil, 50)
        assert comment_uris(activities) == []
        assert like_uris(activities) == []
        assert person_uris(author.person, scope) == []
        refute ActivityFeed.comment_visible?(reply, scope)
      end
    end

    test "a reply to an erased comment shows as its thread's root does" do
      author = person_scope_fixture()
      other = person_scope_fixture()

      for {attrs, shown_to_other?} <- [
            {%{}, true},
            {%{visibility: :private}, false},
            {%{published_at_utc: nil, published_at_local: nil, published_tz: nil}, false}
          ] do
        post = attrs |> Map.put(:author_uri, author.person.uri) |> post_fixture()
        reply = draft_comment_fixture(author, erased_comment_fixture(author, post))
        like_fixture(%{author_uri: person_fixture().uri, object_uri: reply.uri})

        for {scope, shown?} <- [{author, true}, {other, shown_to_other?}] do
          assert reply.uri in home_uris(scope) == shown?
          assert reply.uri in person_uris(author.person, scope) == shown?
          assert ActivityFeed.comment_visible?(reply, scope) == shown?

          {activities, _more?} = ActivityFeed.build_feed_activities(scope, nil, 50)
          assert reply.uri in like_uris(activities) == shown?
        end
      end
    end

    test "a reply in another server's thread shows though its parent was erased" do
      author = person_scope_fixture()
      theirs = %{undated_remote_note_fixture() | context: "https://remote.example.com/contexts/1"}
      reply = draft_comment_fixture(author, erased_comment_fixture(author, theirs))

      assert reply.uri in home_uris(author)
    end

    test "a reply below a remote reply to an erased comment goes by its own thread" do
      author = person_scope_fixture()
      post = post_fixture()

      silent =
        checkin_fixture(%{
          type: :note,
          origin: :remote,
          author_uri: "https://remote.example.com/users/bob",
          in_reply_to_uri: erased_comment_fixture(author, post).uri,
          context: nil
        })

      answer = draft_comment_fixture(author, %{silent | context: post.context})

      assert answer.uri in home_uris(author)
      assert ActivityFeed.comment_visible?(answer, author)
      assert ActivityFeed.comment_root(answer).id == post.id
    end

    test "a reply naming no thread doesn't take up an old post's that has none" do
      author = person_scope_fixture()
      old = post_fixture() |> Ecto.Changeset.change(context: nil) |> Repo.update!()

      reply_in = fn context ->
        author
        |> draft_comment_fixture(erased_comment_fixture(author, old))
        |> Ecto.Changeset.change(context: context)
        |> Repo.update!()
      end

      shown = reply_in.(old.uri)
      reply_in.(nil)

      assert home_uris(author) == [shown.uri]
    end

    test "threads of erased comments are looked up in one query a list" do
      author = person_scope_fixture()

      for _ <- 1..3,
          do: draft_comment_fixture(author, erased_comment_fixture(author, post_fixture()))

      test_pid = self()
      handler = "thread-lookups-#{System.unique_integer()}"

      :telemetry.attach(
        handler,
        [:revix, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == test_pid and query =~ ~s("context" = ANY), do: send(test_pid, :lookup)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert length(home_uris(author)) == 3
      assert_received :lookup
      refute_received :lookup
    end

    test "a reply whose remote parent is gone still shows" do
      parent = undated_remote_note_fixture()
      reply = comment_fixture(person_scope_fixture(), parent)
      Repo.delete!(parent)

      assert reply.uri in home_uris(person_scope_fixture())
    end

    test "a reply to an undated remote note still shows" do
      reply = comment_fixture(person_scope_fixture(), undated_remote_note_fixture())

      assert reply.uri in home_uris(person_scope_fixture())
    end
  end
end
