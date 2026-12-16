defmodule Revix.NotificationsWiringTest do
  @moduledoc """
  Verifies that the triggering contexts call `Revix.Notifications` on the
  success path (and not on failure paths), using the Mox mock as the impl.
  """
  use Revix.DataCase, async: false

  import Mox
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures

  alias Revix.Entries
  alias Revix.EntryPeople
  alias Revix.Likes
  alias Revix.People

  setup :verify_on_exit!

  setup do
    Application.put_env(:revix, :notifications_impl, Revix.NotificationsMock)
    on_exit(fn -> Application.delete_env(:revix, :notifications_impl) end)
    # person_fixture -> magic-link login fires notify_registration; allow it.
    stub(Revix.NotificationsMock, :notify_registration, fn _ -> :ok end)
    stub(Revix.NotificationsMock, :notify_new_entry, fn _ -> :ok end)
    stub(Revix.NotificationsMock, :notify_like, fn _ -> :ok end)
    stub(Revix.NotificationsMock, :notify_reply, fn _ -> :ok end)
    stub(Revix.NotificationsMock, :notify_companion_tag, fn _ -> :ok end)
    stub(Revix.NotificationsMock, :notify_entry_companions, fn _ -> :ok end)
    stub(Revix.NotificationsMock, :retract_companion_tag, fn _, _ -> :ok end)
    stub(Revix.NotificationsMock, :refresh_entry_notifications, fn _ -> :ok end)
    stub(Revix.NotificationsMock, :retract_entry_notifications, fn _ -> :ok end)
    :ok
  end

  defp inbound_note_fixture(attrs \\ %{}) do
    n = System.unique_integer([:positive])

    {:ok, note} =
      Entries.Inbound.create_inbound_note(
        Map.merge(
          %{
            uri: "https://remote.example.com/notes/#{n}",
            url: "https://remote.example.com/notes/#{n}",
            author_uri: "https://remote.example.com/users/al",
            content_html: "<p>Hi</p>",
            published_at_utc: ~U[2026-05-14 10:00:00Z]
          },
          attrs
        )
      )

    note
  end

  defp checkin_uri(id), do: "https://example.com/checkins/#{id}"
  defp checkin_url(id, _slug), do: "https://example.com/checkins/#{id}"

  describe "Entries" do
    test "create_local_checkin fires notify_new_entry" do
      test_pid = self()
      scope = person_scope_fixture()
      place = place_fixture()

      expect(Revix.NotificationsMock, :notify_new_entry, fn entry ->
        send(test_pid, {:notified, entry.type})
        :ok
      end)

      attrs = %{
        "starts_at_local" => NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute),
        "starts_tz" => "Etc/UTC",
        "content" => "hello"
      }

      {:ok, _checkin} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2)

      assert_receive {:notified, :checkin}
    end

    test "the LiveView publish flow (enqueue_delivery: false then enqueue_delivery/2) fires notify_new_entry once" do
      test_pid = self()
      scope = person_scope_fixture()
      place = place_fixture()

      expect(Revix.NotificationsMock, :notify_new_entry, 1, fn entry ->
        send(test_pid, {:notified, entry.type})
        :ok
      end)

      attrs = %{
        "starts_at_local" => NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute),
        "starts_tz" => "Etc/UTC",
        "content" => "with a companion"
      }

      companion = person_fixture()

      # mirrors CheckinNewLive: create with companions, delivery deferred, then
      # the LiveView enqueues delivery itself after the transaction commits
      {:ok, checkin} =
        Entries.create_local_checkin_with_companions(
          scope,
          place,
          attrs,
          &checkin_uri/1,
          &checkin_url/2,
          [companion.uri],
          mode: :publish,
          enqueue_delivery: false
        )

      Entries.enqueue_delivery(checkin, "Create")

      assert_receive {:notified, :checkin}
    end

    test "create_local_checkin_with_companions notifies each companion tagged at creation" do
      test_pid = self()
      scope = person_scope_fixture()
      [a, b] = [person_fixture(), person_fixture()]

      expect(Revix.NotificationsMock, :notify_companion_tag, 2, fn ep ->
        send(test_pid, {:tagged, ep.entry_uri, ep.person_uri})
        :ok
      end)

      {:ok, checkin} =
        Entries.create_local_checkin_with_companions(
          scope,
          place_fixture(),
          %{
            "starts_at_local" => NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute),
            "starts_tz" => "Etc/UTC"
          },
          &checkin_uri/1,
          &checkin_url/2,
          [a.uri, b.uri]
        )

      checkin_uri = checkin.uri
      a_uri = a.uri
      b_uri = b.uri
      assert_receive {:tagged, ^checkin_uri, ^a_uri}
      assert_receive {:tagged, ^checkin_uri, ^b_uri}
    end

    test "create_local_checkin_with_companions notifies no one when the checkin is invalid" do
      scope = person_scope_fixture()
      expect(Revix.NotificationsMock, :notify_companion_tag, 0, fn _ -> :ok end)

      assert {:error, %Ecto.Changeset{}} =
               Entries.create_local_checkin_with_companions(
                 scope,
                 place_fixture(),
                 %{"starts_tz" => "Etc/UTC"},
                 &checkin_uri/1,
                 &checkin_url/2,
                 [person_fixture().uri]
               )
    end

    test "create_local_post_with_companions notifies each companion tagged at creation" do
      test_pid = self()
      scope = person_scope_fixture()
      companion = person_fixture()

      expect(Revix.NotificationsMock, :notify_companion_tag, 1, fn ep ->
        send(test_pid, {:tagged, ep.entry_uri, ep.person_uri})
        :ok
      end)

      {:ok, post} =
        Entries.create_local_post_with_companions(
          scope,
          %{"name" => "Tagged", "content" => "body", "published_tz" => "UTC"},
          fn id -> "https://example.com/posts/#{id}" end,
          fn %{id: id} -> "https://example.com/posts/#{id}" end,
          [companion.uri]
        )

      post_uri = post.uri
      companion_uri = companion.uri
      assert_receive {:tagged, ^post_uri, ^companion_uri}
    end

    test "create_local_post_with_companions notifies no one when the post is invalid" do
      scope = person_scope_fixture()
      expect(Revix.NotificationsMock, :notify_companion_tag, 0, fn _ -> :ok end)

      assert {:error, %Ecto.Changeset{}} =
               Entries.create_local_post_with_companions(
                 scope,
                 %{"published_tz" => "Not/AZone"},
                 fn id -> "https://example.com/posts/#{id}" end,
                 fn %{id: id} -> "https://example.com/posts/#{id}" end,
                 [person_fixture().uri]
               )
    end

    test "create_local_post_with_companions LiveView flow fires notify_new_entry once" do
      test_pid = self()
      scope = person_scope_fixture()
      companion = person_fixture()

      expect(Revix.NotificationsMock, :notify_new_entry, 1, fn entry ->
        send(test_pid, {:notified, entry.type})
        :ok
      end)

      post_uri = fn id -> "https://example.com/posts/#{id}" end
      post_url = fn %{id: id} -> "https://example.com/posts/#{id}" end

      {:ok, post} =
        Entries.create_local_post_with_companions(
          scope,
          %{"name" => "Owner post", "content" => "body", "published_tz" => "UTC"},
          post_uri,
          post_url,
          [companion.uri],
          [],
          mode: :publish,
          enqueue_delivery: false
        )

      Entries.enqueue_delivery(post, "Create")

      assert_receive {:notified, :post}
    end

    test "an entry update does not fire notify_new_entry" do
      scope = person_scope_fixture()
      place = place_fixture()

      # exactly zero notify_new_entry calls across create + update
      expect(Revix.NotificationsMock, :notify_new_entry, 1, fn _ -> :ok end)

      attrs = %{
        "starts_at_local" => NaiveDateTime.add(NaiveDateTime.utc_now(:second), -30, :minute),
        "starts_tz" => "Etc/UTC",
        "content" => "original"
      }

      {:ok, checkin} =
        Entries.create_local_checkin(scope, place, attrs, &checkin_uri/1, &checkin_url/2)

      {:ok, _updated} =
        Entries.update_local_checkin(checkin, %{"content" => "edited"}, scope.role)
    end

    test "update_local_post fires refresh_entry_notifications with the edited post" do
      test_pid = self()
      post = post_fixture(%{name: "Before"})

      expect(Revix.NotificationsMock, :refresh_entry_notifications, 1, fn entry ->
        send(test_pid, {:refreshed, entry.uri, entry.name})
        :ok
      end)

      {:ok, _} =
        Entries.update_local_post(post, %{"name" => "After"}, :user, fn %{id: id} ->
          "https://example.com/posts/#{id}"
        end)

      post_uri = post.uri
      assert_receive {:refreshed, ^post_uri, "After"}
    end

    test "update_local_checkin fires refresh_entry_notifications with the edited checkin" do
      test_pid = self()
      checkin = checkin_fixture(%{content: "before"})

      expect(Revix.NotificationsMock, :refresh_entry_notifications, 1, fn entry ->
        send(test_pid, {:refreshed, entry.uri, entry.content})
        :ok
      end)

      {:ok, _} = Entries.update_local_checkin(checkin, %{"content" => "after"})

      checkin_uri = checkin.uri
      assert_receive {:refreshed, ^checkin_uri, "after"}
    end

    test "the LiveView edit flow (enqueue_delivery: false then enqueue_delivery/2) refreshes once" do
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :refresh_entry_notifications, 1, fn _ -> :ok end)

      {:ok, updated} =
        Entries.update_local_checkin(checkin, %{"content" => "edited"}, :user,
          enqueue_delivery: false
        )

      Entries.enqueue_delivery(updated, "Update")
    end

    test "a failed update does not fire refresh_entry_notifications" do
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :refresh_entry_notifications, 0, fn _ -> :ok end)

      assert {:error, _changeset} =
               Entries.update_local_checkin(checkin, %{"starts_tz" => "Not/AZone"}, :owner)
    end

    test "editing a comment does not fire refresh_entry_notifications" do
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin_fixture())

      expect(Revix.NotificationsMock, :refresh_entry_notifications, 0, fn _ -> :ok end)

      {:ok, _} = Entries.Notes.update_note(scope, comment, %{"content" => "edited comment"})
    end

    test "saving a draft post does not fire refresh_entry_notifications" do
      draft =
        post_fixture(%{published_at_utc: nil, published_at_local: nil, published_tz: nil})

      expect(Revix.NotificationsMock, :refresh_entry_notifications, 0, fn _ -> :ok end)

      {:ok, _} = Entries.update_draft_post(draft, %{"name" => "Still a draft"})
    end

    test "first publication fires notify_new_entry, not refresh_entry_notifications" do
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :notify_new_entry, 1, fn _ -> :ok end)
      expect(Revix.NotificationsMock, :refresh_entry_notifications, 0, fn _ -> :ok end)

      Entries.enqueue_delivery(checkin, "Create")
    end

    test "tombstoning a published entry does not fire refresh_entry_notifications" do
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :refresh_entry_notifications, 0, fn _ -> :ok end)

      {:ok, _} = Entries.tombstone_entry(checkin)
    end

    test "tombstoning a published post fires retract_entry_notifications" do
      test_pid = self()
      post = post_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn uris ->
        send(test_pid, {:retracted, uris})
        :ok
      end)

      {:ok, _} = Entries.tombstone_entry(post)

      post_uri = post.uri
      assert_receive {:retracted, [^post_uri]}
    end

    test "tombstoning a published checkin fires retract_entry_notifications" do
      test_pid = self()
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn uris ->
        send(test_pid, {:retracted, uris})
        :ok
      end)

      {:ok, _} = Entries.tombstone_entry(checkin)

      checkin_uri = checkin.uri
      assert_receive {:retracted, [^checkin_uri]}
    end

    test "hard-deleting a published post fires retract_entry_notifications" do
      post = post_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn _ -> :ok end)

      {:ok, _} = Entries.delete_entry(post)
    end

    test "hard-deleting a published checkin fires retract_entry_notifications" do
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn _ -> :ok end)

      {:ok, _} = Entries.delete_entry(checkin)
    end

    test "deleting a draft does not fire retract_entry_notifications" do
      draft =
        post_fixture(%{published_at_utc: nil, published_at_local: nil, published_tz: nil})

      expect(Revix.NotificationsMock, :retract_entry_notifications, 0, fn _ -> :ok end)

      {:ok, _} = Entries.delete_entry(draft)
    end

    test "tombstoning a comment fires retract_entry_notifications" do
      test_pid = self()
      scope = person_scope_fixture()
      comment = comment_fixture(scope, checkin_fixture())

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn uris ->
        send(test_pid, {:retracted, uris})
        :ok
      end)

      {:ok, _} = Entries.tombstone_entry(comment)

      comment_uri = comment.uri
      assert_receive {:retracted, [^comment_uri]}
    end

    test "hard-deleting a published event fires retract_entry_notifications" do
      event = checkin_fixture(%{type: :event})

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn _ -> :ok end)

      {:ok, _} = Entries.delete_entry(event)
    end

    test "a remote author deleting their note fires retract_entry_notifications" do
      test_pid = self()
      note = inbound_note_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn uris ->
        send(test_pid, {:retracted, uris})
        :ok
      end)

      {:ok, _} = Entries.Inbound.delete_inbound_note(note.uri, note.author_uri)

      note_uri = note.uri
      assert_receive {:retracted, [^note_uri]}
    end

    test "a rejected or no-op remote delete does not fire retract_entry_notifications" do
      note = inbound_note_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 0, fn _ -> :ok end)

      :ok =
        Entries.Inbound.delete_inbound_note(note.uri, "https://remote.example.com/users/mallory")

      :ok =
        Entries.Inbound.delete_inbound_note(
          "https://remote.example.com/notes/gone",
          note.author_uri
        )
    end

    test "editing or first publishing an entry does not fire retract_entry_notifications" do
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 0, fn _ -> :ok end)

      Entries.enqueue_delivery(checkin, "Create")
      {:ok, _} = Entries.update_local_checkin(checkin, %{"content" => "edited"})
    end

    test "create_comment fires notify_reply" do
      test_pid = self()
      scope = person_scope_fixture()
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :notify_reply, fn note ->
        send(test_pid, {:reply, note.type})
        :ok
      end)

      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, _comment} =
        Entries.Notes.create_reply(
          scope,
          checkin,
          %{"content" => "hi", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      assert_receive {:reply, :note}
    end

    test "create_inbound_note fires notify_reply" do
      test_pid = self()
      parent = checkin_fixture()

      expect(Revix.NotificationsMock, :notify_reply, fn _note ->
        send(test_pid, :inbound_reply)
        :ok
      end)

      {:ok, _note} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/1",
          url: "https://remote.example.com/notes/1",
          author_uri: "https://remote.example.com/users/rae",
          in_reply_to_uri: parent.uri,
          context: parent.context,
          content_html: "remote comment",
          published_at_utc: DateTime.utc_now(:second)
        })

      assert_receive :inbound_reply
    end

    test "an inbound remote reply to a local comment fires notify_reply with the descendant note" do
      test_pid = self()
      author_scope = person_scope_fixture()
      checkin = checkin_fixture(%{author_uri: author_scope.person.uri})
      uri_fn = fn id -> "https://example.com/notes/#{id}" end

      {:ok, comment} =
        Entries.Notes.create_reply(
          author_scope,
          checkin,
          %{"content" => "local comment", "published_tz" => "UTC"},
          uri_fn,
          uri_fn
        )

      expect(Revix.NotificationsMock, :notify_reply, fn note ->
        send(test_pid, {:inbound_descendant_reply, note.in_reply_to_uri})
        :ok
      end)

      {:ok, _note} =
        Entries.Inbound.create_inbound_note(%{
          uri: "https://remote.example.com/notes/deep",
          url: "https://remote.example.com/notes/deep",
          author_uri: "https://remote.example.com/users/rae",
          in_reply_to_uri: comment.uri,
          context: checkin.context,
          content_html: "remote reply to the comment",
          published_at_utc: DateTime.utc_now(:second)
        })

      assert_receive {:inbound_descendant_reply, in_reply_to}
      assert in_reply_to == comment.uri
    end
  end

  describe "EntryPeople companion tagging" do
    test "add_companion fires notify_companion_tag on a new tag" do
      test_pid = self()
      scope = person_scope_fixture()
      checkin = checkin_fixture(%{author_uri: scope.person.uri})
      companion = person_fixture()

      expect(Revix.NotificationsMock, :notify_companion_tag, fn ep ->
        send(test_pid, {:tagged, ep.person_uri})
        :ok
      end)

      {:ok, _ep} = EntryPeople.add_companion(scope, checkin.uri, companion.uri)
      assert_receive {:tagged, person_uri}
      assert person_uri == companion.uri
    end

    test "a repeat add_companion (idempotent) does not fire notify_companion_tag again" do
      scope = person_scope_fixture()
      checkin = checkin_fixture(%{author_uri: scope.person.uri})
      companion = person_fixture()

      # exactly one call across the two adds
      expect(Revix.NotificationsMock, :notify_companion_tag, 1, fn _ -> :ok end)

      {:ok, _} = EntryPeople.add_companion(scope, checkin.uri, companion.uri)
      {:ok, _} = EntryPeople.add_companion(scope, checkin.uri, companion.uri)
    end

    test "remove_companion fires retract_companion_tag on success" do
      test_pid = self()
      scope = person_scope_fixture()
      checkin = checkin_fixture(%{author_uri: scope.person.uri})
      companion = person_fixture()
      {:ok, _} = EntryPeople.add_companion(scope, checkin.uri, companion.uri)

      expect(Revix.NotificationsMock, :retract_companion_tag, fn entry_uri, person_uri ->
        send(test_pid, {:retracted, entry_uri, person_uri})
        :ok
      end)

      {:ok, _} = EntryPeople.remove_companion(scope, checkin.uri, companion.uri)
      assert_receive {:retracted, entry_uri, person_uri}
      assert entry_uri == checkin.uri
      assert person_uri == companion.uri
    end

    test "remove_companion on a missing association does not fire retract_companion_tag" do
      scope = person_scope_fixture()
      checkin = checkin_fixture(%{author_uri: scope.person.uri})
      stranger = person_fixture()

      expect(Revix.NotificationsMock, :retract_companion_tag, 0, fn _, _ -> :ok end)

      assert {:error, :not_found} =
               EntryPeople.remove_companion(scope, checkin.uri, stranger.uri)
    end

    test "publishing a draft with companions fires notify_entry_companions" do
      test_pid = self()
      scope = person_scope_fixture()
      companion = person_fixture()

      post_uri = fn id -> "https://example.com/posts/#{id}" end
      post_url = fn %{id: id} -> "https://example.com/posts/#{id}" end

      {:ok, draft} =
        Entries.create_local_post_with_companions(
          scope,
          %{"name" => "Draft", "content" => "body", "published_tz" => "UTC"},
          post_uri,
          post_url,
          [companion.uri],
          [],
          mode: :draft,
          enqueue_delivery: false
        )

      # exactly one fan-out call, mirroring PostEditLive: publish with delivery
      # deferred, then enqueue after the transaction commits
      expect(Revix.NotificationsMock, :notify_entry_companions, 1, fn entry ->
        send(test_pid, {:fan_out, entry.uri})
        :ok
      end)

      {:ok, published} =
        Entries.publish_local_post(draft, %{"published_tz" => "UTC"}, scope.role, post_url,
          enqueue_delivery: false
        )

      Entries.enqueue_delivery(published, "Create")
      assert_receive {:fan_out, uri}
      assert uri == published.uri
    end
  end

  describe "People remote deletion" do
    test "delete_remote_person fires retract_entry_notifications with their entry uris" do
      test_pid = self()
      note_a = inbound_note_fixture()
      note_b = inbound_note_fixture()
      other = inbound_note_fixture(%{author_uri: "https://remote.example.com/users/bo"})

      {:ok, person} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: note_a.author_uri,
          public_key: "k",
          username: "al"
        })

      expect(Revix.NotificationsMock, :retract_entry_notifications, 1, fn uris ->
        send(test_pid, {:retracted, Enum.sort(uris)})
        :ok
      end)

      expect(Revix.NotificationsMock, :retract_actor_notifications, 1, fn uri ->
        send(test_pid, {:retracted_actor, uri})
        :ok
      end)

      assert :ok = Revix.People.RemoteActors.delete_remote_person(person)

      actor_uri = person.uri
      assert_receive {:retracted_actor, ^actor_uri}
      expected = Enum.sort([note_a.uri, note_b.uri])
      assert_receive {:retracted, ^expected}
      refute other.uri in expected
    end

    test "delete_remote_person of a local person does not fire retract_entry_notifications" do
      local = person_fixture()

      expect(Revix.NotificationsMock, :retract_entry_notifications, 0, fn _ -> :ok end)
      expect(Revix.NotificationsMock, :retract_actor_notifications, 0, fn _ -> :ok end)

      assert {:error, :local_person} = Revix.People.RemoteActors.delete_remote_person(local)
    end
  end

  describe "Likes" do
    test "like_entry fires notify_like" do
      test_pid = self()
      liker = person_scope_fixture()
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :notify_like, fn like ->
        send(test_pid, {:liked, like.object_uri})
        :ok
      end)

      {:ok, _like} = Likes.like_entry(liker, checkin.uri, "UTC")
      assert_receive {:liked, object_uri}
      assert object_uri == checkin.uri
    end

    test "a self-like does not fire notify_like" do
      author = person_scope_fixture()
      own_checkin = checkin_fixture(%{author_uri: author.person.uri})

      # expect exactly zero calls; verify_on_exit! enforces it.
      expect(Revix.NotificationsMock, :notify_like, 0, fn _ -> :ok end)

      assert {:error, :self_like} = Likes.like_entry(author, own_checkin.uri, "UTC")
    end

    test "Inbound.upsert_like fires notify_like for a remote like" do
      test_pid = self()
      checkin = checkin_fixture()

      expect(Revix.NotificationsMock, :notify_like, fn like ->
        send(test_pid, {:inbound_liked, like.object_uri})
        :ok
      end)

      {:ok, _like} =
        Likes.Inbound.upsert_like(%{
          author_uri: "https://remote.example.com/users/rae",
          object_uri: checkin.uri,
          like_uri: "https://remote.example.com/likes/1"
        })

      assert_receive {:inbound_liked, object_uri}
      assert object_uri == checkin.uri
    end

    test "Inbound.import_like notifies no one" do
      checkin = checkin_fixture()
      expect(Revix.NotificationsMock, :notify_like, 0, fn _like -> :ok end)

      assert {:ok, %Revix.Likes.Like{}} =
               Likes.Inbound.import_like(%{
                 author_uri: "https://remote.example.com/users/rae",
                 object_uri: checkin.uri,
                 like_uri: "https://remote.example.com/likes/1",
                 published_at_utc: ~U[2026-12-01 00:00:00Z]
               })
    end
  end

  describe "People registration" do
    test "completing magic-link confirmation fires notify_registration" do
      test_pid = self()
      person = unconfirmed_person_fixture()

      expect(Revix.NotificationsMock, :notify_registration, fn confirmed ->
        send(test_pid, {:registered, confirmed.id})
        :ok
      end)

      token =
        extract_person_token(fn url -> People.deliver_login_instructions(person, url) end)

      {:ok, {_person, _}} = People.login_person_by_magic_link(token)
      assert_receive {:registered, id}
      assert id == person.id
    end
  end
end
