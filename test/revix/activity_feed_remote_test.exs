defmodule Revix.ActivityFeedRemoteTest do
  @moduledoc "Remote entries reach activity lists only for people who follow their author."
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.TagsFixtures

  alias Revix.ActivityFeed
  alias Revix.Entries.Inbound
  alias Revix.Follows.Follow
  alias Revix.Likes.Like

  @author "https://remote.example.com/users/alice"

  setup do
    {:ok, _} = Revix.Federation.Actors.upsert_remote_person(%{uri: @author})
    viewer = person_fixture()
    %{viewer: viewer, scope: person_scope_fixture(viewer)}
  end

  defp follow(viewer, attrs \\ %{}) do
    Repo.insert!(
      struct(
        %Follow{
          uri: "https://example.com/follows/#{System.unique_integer([:positive])}",
          follower_uri: viewer.uri,
          following_uri: @author,
          origin: :local,
          accepted_at: ~U[2026-12-01 00:00:00Z]
        },
        attrs
      )
    )
  end

  defp remote_note(slug, attrs \\ %{}) do
    {:ok, note} =
      Inbound.create_inbound_note(
        Map.merge(
          %{
            uri: "https://remote.example.com/notes/#{slug}",
            url: "https://remote.example.com/notes/#{slug}",
            author_uri: @author,
            content_html: slug,
            published_at_utc: ~U[2026-12-01 10:00:00Z]
          },
          attrs
        )
      )

    note
  end

  defp remote_checkin do
    {:ok, checkin} =
      Inbound.create_inbound_checkin(%{
        uri: "https://remote.example.com/checkins/1",
        url: "https://remote.example.com/checkins/1",
        author_uri: @author,
        content_html: "here",
        place_uri: "https://remote.example.com/places/1",
        starts_at_utc: ~U[2026-12-01 09:00:00Z],
        published_at_utc: ~U[2026-12-01 09:00:00Z]
      })

    checkin
  end

  defp local_like(object_uri, author_uri) do
    Repo.insert!(%Like{
      like_uri: "https://example.com/likes/#{System.unique_integer([:positive])}",
      author_uri: author_uri,
      object_uri: object_uri,
      origin: :local,
      published_at_utc: ~U[2026-12-02 00:00:00Z],
      published_at_local: ~N[2026-12-02 00:00:00],
      published_tz: "UTC"
    })
  end

  defp ids(activities), do: Enum.map(activities, fn {kind, e} -> {kind, e.id} end)

  describe "tag lists" do
    setup do
      tag = tag_fixture(%{author_uri: @author, name: "Walks"})
      note = remote_note("tagged")
      checkin = remote_checkin()
      entry_tag_fixture(note, tag)
      entry_tag_fixture(checkin, tag)
      %{tag: tag, note: note, checkin: checkin}
    end

    test "hide remote entries from signed-out visitors", %{tag: tag} do
      assert ActivityFeed.build_tag_activities(tag, nil, 10) == []
      assert {[], false} = ActivityFeed.build_tag_activities(tag, nil, nil, 10)
    end

    test "hide remote entries from people who don't follow the author", %{tag: tag, scope: scope} do
      assert ActivityFeed.build_tag_activities(tag, scope, 10) == []
    end

    test "hide them while the follow is pending", %{tag: tag, scope: scope, viewer: viewer} do
      follow(viewer, %{accepted_at: nil})
      assert ActivityFeed.build_tag_activities(tag, scope, 10) == []
    end

    test "hide them after the follow ends", %{tag: tag, scope: scope, viewer: viewer} do
      follow(viewer, %{unfollowed_at: ~U[2026-12-02 00:00:00Z]})
      assert ActivityFeed.build_tag_activities(tag, scope, 10) == []
    end

    test "show remote entries to followers", %{
      tag: tag,
      scope: scope,
      viewer: viewer,
      note: note,
      checkin: checkin
    } do
      follow(viewer)

      assert ids(ActivityFeed.build_tag_activities(tag, scope, 10)) ==
               [{:post, note.id}, {:checkin, checkin.id}]

      assert {[{:post, _}], true} = ActivityFeed.build_tag_activities(tag, scope, nil, 1)
    end

    test "still show local entries to everyone", %{viewer: viewer} do
      tag = tag_fixture(%{author_uri: viewer.uri, name: "Mine"})
      checkin = checkin_fixture(%{author_uri: viewer.uri})
      entry_tag_fixture(checkin, tag)

      assert ids(ActivityFeed.build_tag_activities(tag, nil, 10)) == [{:checkin, checkin.id}]
    end
  end

  describe "home feed" do
    test "shows a followed author's remote notes to signed-in followers", %{
      scope: scope,
      viewer: viewer
    } do
      follow(viewer)
      top = remote_note("top")

      reply =
        remote_note("reply", %{
          in_reply_to_uri: top.uri,
          published_at_utc: ~U[2026-12-01 11:00:00Z]
        })

      activities = ActivityFeed.build_feed_activities(scope, nil, 10) |> elem(0)
      assert {:comment, reply.id} in ids(activities)
      assert {:note, top.id} in ids(activities)

      {page, false} = ActivityFeed.build_feed_activities(scope, nil, 10)
      assert {:note, top.id} in ids(page)
      assert {:comment, reply.id} in ids(page)
    end

    test "leaves out remote notes from authors the viewer doesn't follow", %{scope: scope} do
      follow(person_fixture())
      remote_note("unfollowed")

      assert ActivityFeed.build_feed_activities(scope, nil, 10) |> elem(0) == []
      assert {[], false} = ActivityFeed.build_feed_activities(scope, nil, 10)
    end

    test "leaves out deleted remote notes", %{scope: scope, viewer: viewer} do
      follow(viewer)

      remote_note("gone", %{})
      |> Ecto.Changeset.change(tombstoned_at: ~U[2026-12-02 00:00:00Z])
      |> Repo.update!()

      assert ActivityFeed.build_feed_activities(scope, nil, 10) |> elem(0) == []
    end

    test "never shows remote notes signed out", %{viewer: viewer} do
      follow(viewer)
      remote_note("public")

      assert ActivityFeed.build_feed_activities(nil, 10) == []
    end

    test "shows a local like of a remote checkin only to signed-in people", %{
      scope: scope,
      viewer: viewer
    } do
      checkin = remote_checkin()
      like = local_like(checkin.uri, viewer.uri)

      assert ActivityFeed.build_feed_activities(nil, 10) == []
      assert [{:like, %{id: id}}] = ActivityFeed.build_feed_activities(scope, nil, 10) |> elem(0)
      assert id == like.id
    end

    test "hides a local like of a remote entry on a signed-out person page", %{viewer: viewer} do
      checkin = remote_checkin()
      local_like(checkin.uri, viewer.uri)

      assert ActivityFeed.build_person_activities(viewer, nil, 10) == []
    end
  end
end
