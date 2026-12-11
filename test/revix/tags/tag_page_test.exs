defmodule Revix.Tags.TagPageTest do
  @moduledoc "What the tag page lists: entries, traces, places, waypoints, same-slug tags."
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures
  import Revix.TracesFixtures

  alias Revix.ActivityFeed
  alias Revix.Entries
  alias Revix.Tags

  setup do
    author = person_fixture()
    %{author: author, tag: tag_fixture(%{author_uri: author.uri, name: "Hiking"})}
  end

  defp ids(list), do: Enum.map(list, & &1.id)

  describe "entries for a tag" do
    test "checkins: published and tagged only, newest first", %{tag: tag, author: author} do
      old = checkin_fixture(%{author_uri: author.uri, starts_at_utc: ~U[2026-01-01 00:00:00Z]})
      new = checkin_fixture(%{author_uri: author.uri, starts_at_utc: ~U[2026-02-01 00:00:00Z]})

      draft =
        checkin_fixture(%{
          author_uri: author.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      _untagged = checkin_fixture(%{author_uri: author.uri})
      for e <- [old, new, draft], do: entry_tag_fixture(e, tag)

      assert ids(Entries.get_recent_checkins_for_tag(tag, 10)) == [new.id, old.id]
      assert ids(Entries.get_recent_checkins_for_tag(tag, 1)) == [new.id]

      assert ids(Entries.get_recent_checkins_for_tag(tag, 10, before: new.starts_at_utc)) ==
               [old.id]
    end

    test "checkins come with their tags preloaded", %{tag: tag, author: author} do
      checkin = checkin_fixture(%{author_uri: author.uri})
      entry_tag_fixture(checkin, tag)
      assert [%{tags: [%{id: id}]}] = Entries.get_recent_checkins_for_tag(tag, 10)
      assert id == tag.id
    end

    test "posts: published and tagged; top-level remote notes only for the author's followers", %{
      tag: tag,
      author: author
    } do
      post = post_fixture(%{author_uri: author.uri, published_at_utc: ~U[2026-03-01 00:00:00Z]})
      draft = draft_post_fixture(%{author_uri: author.uri})

      note =
        post_fixture(%{
          type: :note,
          origin: :remote,
          author_uri: author.uri,
          published_at_utc: ~U[2026-02-01 00:00:00Z]
        })

      reply = post_fixture(%{type: :note, author_uri: author.uri, in_reply_to_uri: post.uri})
      for e <- [post, draft, note, reply], do: entry_tag_fixture(e, tag)

      assert ids(Entries.get_recent_posts_for_tag(tag, 10)) == [post.id]

      follower = person_fixture()

      Revix.Repo.insert!(%Revix.Follows.Follow{
        uri: "https://example.com/follows/#{System.unique_integer([:positive])}",
        follower_uri: follower.uri,
        following_uri: author.uri,
        origin: :local,
        accepted_at: ~U[2026-01-01 00:00:00Z]
      })

      assert ids(Entries.get_recent_posts_for_tag(tag, 10, viewer_uri: follower.uri)) ==
               [post.id, note.id]

      assert ids(
               Entries.get_recent_posts_for_tag(tag, 10,
                 before: post.published_at_utc,
                 viewer_uri: follower.uri
               )
             ) == [note.id]
    end

    test "build_tag_activities/3 interleaves checkins and posts", %{tag: tag, author: author} do
      checkin =
        checkin_fixture(%{author_uri: author.uri, starts_at_utc: ~U[2026-01-01 00:00:00Z]})

      post = post_fixture(%{author_uri: author.uri, published_at_utc: ~U[2026-02-01 00:00:00Z]})
      entry_tag_fixture(checkin, tag)
      entry_tag_fixture(post, tag)

      assert [{:post, %{id: p}}, {:checkin, %{id: c}}] =
               ActivityFeed.build_tag_activities(tag, nil, 10)

      assert {p, c} == {post.id, checkin.id}
      assert [{:post, _}] = ActivityFeed.build_tag_activities(tag, nil, 1)
    end

    test "build_tag_activities/4 pages by cursor", %{tag: tag, author: author} do
      checkin =
        checkin_fixture(%{author_uri: author.uri, starts_at_utc: ~U[2026-01-01 00:00:00Z]})

      post = post_fixture(%{author_uri: author.uri, published_at_utc: ~U[2026-02-01 00:00:00Z]})
      entry_tag_fixture(checkin, tag)
      entry_tag_fixture(post, tag)

      assert {[{:post, _}], true} = ActivityFeed.build_tag_activities(tag, nil, nil, 1)

      assert {[{:checkin, _}], false} =
               ActivityFeed.build_tag_activities(tag, nil, post.published_at_utc, 1)
    end
  end

  describe "entry visibility on a tag" do
    test "lists only what the viewer may see", %{tag: tag, author: author} do
      public = post_fixture(%{author_uri: author.uri, visibility: :public})
      instance = checkin_fixture(%{author_uri: author.uri, visibility: :instance})
      private = post_fixture(%{author_uri: author.uri, visibility: :private})
      for e <- [public, instance, private], do: entry_tag_fixture(e, tag)

      seen = fn scope ->
        tag |> ActivityFeed.build_tag_activities(scope, 10) |> Enum.map(&elem(&1, 1).id)
      end

      assert seen.(nil) == [public.id]
      assert Enum.sort(seen.(person_scope_fixture())) == Enum.sort([public.id, instance.id])

      assert Enum.sort(seen.(Revix.People.Scope.for_person(author))) ==
               Enum.sort([public.id, instance.id, private.id])

      {page, false} = ActivityFeed.build_tag_activities(tag, nil, nil, 10)
      assert Enum.map(page, &elem(&1, 1).id) == [public.id]
    end

    test "places come only from entries the viewer may see", %{tag: tag, author: author} do
      place = place_fixture(%{name: "Secret Spot"})

      checkin =
        checkin_fixture(%{author_uri: author.uri, place_uri: place.uri, visibility: :private})

      entry_tag_fixture(checkin, tag)

      assert Tags.list_places_for_tag(tag) == []

      author_scope = Revix.People.Scope.for_person(author)
      opts = [viewer_uri: author.uri, scope: author_scope]
      assert Enum.map(Tags.list_places_for_tag(tag, opts), & &1.name) == ["Secret Spot"]
    end

    test "places of non-public posts stay hidden", %{tag: tag, author: author} do
      place = place_fixture(%{name: "Quiet Corner"})
      post = post_fixture(%{author_uri: author.uri, visibility: :followers})
      Repo.insert!(%Revix.EntryPlaces.EntryPlace{entry_uri: post.uri, place_uri: place.uri})
      entry_tag_fixture(post, tag)

      assert Tags.list_places_for_tag(tag, scope: person_scope_fixture()) == []

      opts = [viewer_uri: author.uri, scope: Revix.People.Scope.for_person(author)]
      assert Enum.map(Tags.list_places_for_tag(tag, opts), & &1.name) == ["Quiet Corner"]
    end
  end

  describe "traces, places and waypoints for a tag" do
    test "list_traces_for_tag/1 lists tagged traces, newest first", %{tag: tag, author: author} do
      old = trace_fixture(%{author_uri: author.uri, starts_at_utc: ~U[2026-01-01 00:00:00Z]})
      new = trace_fixture(%{author_uri: author.uri, starts_at_utc: ~U[2026-02-01 00:00:00Z]})
      _untagged = trace_fixture(%{author_uri: author.uri})
      trace_tag_fixture(old, tag)
      trace_tag_fixture(new, tag)

      assert ids(Tags.list_traces_for_tag(tag)) == [new.id, old.id]
    end

    test "list_places_for_tag/1 gathers places from published entries and trace waypoints", %{
      tag: tag,
      author: author
    } do
      [cafe, park, summit, hidden, unrelated] =
        for name <- ~w(Cafe Park Summit Hidden Unrelated), do: place_fixture(%{name: name})

      checkin = checkin_fixture(%{author_uri: author.uri, place_uri: cafe.uri})
      post = post_fixture(%{author_uri: author.uri})
      Revix.Repo.insert!(%Revix.EntryPlaces.EntryPlace{entry_uri: post.uri, place_uri: park.uri})

      draft =
        checkin_fixture(%{
          author_uri: author.uri,
          place_uri: hidden.uri,
          published_at_utc: nil,
          published_at_local: nil,
          published_tz: nil
        })

      trace = trace_fixture(%{author_uri: author.uri})
      waypoint_fixture(trace, %{place_uri: summit.uri})
      waypoint_fixture(trace, %{place_uri: cafe.uri, position: 1})
      _other = checkin_fixture(%{author_uri: author.uri, place_uri: unrelated.uri})

      for e <- [checkin, post, draft], do: entry_tag_fixture(e, tag)
      trace_tag_fixture(trace, tag)

      assert Enum.map(Tags.list_places_for_tag(tag), & &1.name) == ["Cafe", "Park", "Summit"]
    end

    test "places of remote entries show only to people who follow their author", %{tag: tag} do
      remote_author = "https://remote.example.com/users/alice"
      [checkin_place, note_place] = for n <- ~w(Faraway Elsewhere), do: place_fixture(%{name: n})

      checkin =
        checkin_fixture(%{
          origin: :remote,
          author_uri: remote_author,
          place_uri: checkin_place.uri
        })

      note = post_fixture(%{author_uri: remote_author})
      note = note |> Ecto.Changeset.change(origin: :remote, type: :note) |> Repo.update!()
      Repo.insert!(%Revix.EntryPlaces.EntryPlace{entry_uri: note.uri, place_uri: note_place.uri})
      for e <- [checkin, note], do: entry_tag_fixture(e, tag)

      follower = person_fixture()

      Repo.insert!(%Revix.Follows.Follow{
        uri: "https://example.com/follows/#{System.unique_integer([:positive])}",
        follower_uri: follower.uri,
        following_uri: remote_author,
        origin: :local,
        accepted_at: ~U[2026-01-01 00:00:00Z]
      })

      names = &Enum.map(&1, fn place -> place.name end)

      assert Tags.list_places_for_tag(tag) == []
      assert Tags.list_places_for_tag(tag, viewer_uri: person_fixture().uri) == []

      assert names.(Tags.list_places_for_tag(tag, viewer_uri: follower.uri)) ==
               ["Elsewhere", "Faraway"]

      assert RevixWeb.TagPage.geo_features(tag, nil) == []
      assert RevixWeb.TagPage.page_assigns(tag, nil).places == []

      follower_scope = Revix.People.Scope.for_person(follower)
      assert length(RevixWeb.TagPage.geo_features(tag, follower_scope)) == 2
      assert length(RevixWeb.TagPage.page_assigns(tag, follower_scope).places) == 2
    end

    test "list_waypoints_for_tag/1 lists tagged traces' waypoints with their trace", %{
      tag: tag,
      author: author
    } do
      trace = trace_fixture(%{author_uri: author.uri})
      waypoint = waypoint_fixture(trace)
      _elsewhere = waypoint_fixture(trace_fixture())
      trace_tag_fixture(trace, tag)

      assert [%{id: id, trace: %{id: trace_id}}] = Tags.list_waypoints_for_tag(tag)
      assert {id, trace_id} == {waypoint.id, trace.id}
    end
  end

  describe "list_matching_tags/1" do
    test "lists other authors' tags with the slug, local first, with authors", %{tag: tag} do
      remote = tag_fixture(%{name: "Hiking", origin: :remote})
      local = tag_fixture(%{name: "Hiking"})
      _different = tag_fixture(%{name: "Biking"})

      assert ids(Tags.list_matching_tags(tag)) == [local.id, remote.id]
      assert [%{author: %Revix.People.Person{}} | _] = Tags.list_matching_tags(tag)
    end

    test "matches by slug alone when the tag has no hashtag" do
      tag = tag_fixture(%{name: "€"})
      same_slug = tag_fixture(%{name: "€"})
      _no_hashtag_either = tag_fixture(%{name: "©"})

      assert tag.hashtag == nil
      assert ids(Tags.list_matching_tags(tag)) == [same_slug.id]
    end

    test "also lists tags whose hashtag matches though the slug differs" do
      tag = tag_fixture(%{name: "Coffee Walks"})
      by_hashtag = tag_fixture(%{name: "CoffeeWalks", origin: :remote})
      by_slug = tag_fixture(%{name: "coffee_walks"})
      _different = tag_fixture(%{name: "Coffee"})

      assert by_slug.hashtag != tag.hashtag
      assert by_hashtag.slug != tag.slug

      assert Enum.sort(ids(Tags.list_matching_tags(tag))) ==
               Enum.sort([by_hashtag.id, by_slug.id])
    end
  end

  describe "list_tag_sitemap_entries/0" do
    test "lists local tags' ids, slugs and update times", %{tag: tag} do
      _remote = tag_fixture(%{origin: :remote})

      assert Tags.list_tag_sitemap_entries() == [
               %{id: tag.id, slug: tag.slug, updated_at: tag.updated_at}
             ]
    end
  end
end
