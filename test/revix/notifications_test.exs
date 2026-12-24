defmodule Revix.NotificationsTest do
  use Revix.DataCase, async: false

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.NotificationsFixtures
  import Swoosh.TestAssertions
  import ExUnit.CaptureLog

  alias Revix.Entries.Entry
  alias Revix.Follows.Follow
  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Notifications
  alias Revix.Notifications.Notification
  alias Revix.People

  # Prevent the real registration hook (fired by person_fixture -> magic link
  # login) from adding noise; each test opts back into the real context.
  setup do
    Application.put_env(:revix, :notifications_impl, __MODULE__.NoopNotifications)
    on_exit(fn -> Application.delete_env(:revix, :notifications_impl) end)
    :ok
  end

  defmodule NoopNotifications do
    @behaviour Revix.Notifications.Behaviour
    def notify_new_entry(_), do: :ok
    def notify_like(_), do: :ok
    def notify_reply(_), do: :ok
    def notify_registration(_), do: :ok
    def notify_companion_tag(_), do: :ok
    def notify_entry_companions(_), do: :ok
    def retract_companion_tag(_, _), do: :ok
    def refresh_entry_notifications(_), do: :ok
    def retract_entry_notifications(_), do: :ok
    def retract_actor_notifications(_), do: :ok
  end

  defp owner_fixture(attrs \\ %{}) do
    person = person_fixture(attrs)
    {:ok, person} = People.set_person_role(person, :owner)
    person
  end

  defp rows_for(recipient_uri) do
    Repo.all(from n in Notification, where: n.recipient_uri == ^recipient_uri)
  end

  describe "set_schedule/2" do
    test "updates the person's cadence" do
      person = person_fixture()
      assert {:ok, updated} = Notifications.set_schedule(person, :weekly)
      assert updated.notification_schedule == :weekly
      assert People.get_person_by_email(person.email).notification_schedule == :weekly
    end

    test "accepts the monthly cadence" do
      person = person_fixture()
      assert {:ok, updated} = Notifications.set_schedule(person, :monthly)
      assert updated.notification_schedule == :monthly
      assert People.get_person_by_email(person.email).notification_schedule == :monthly
    end

    test "rejects an invalid cadence" do
      person = person_fixture()
      assert {:error, changeset} = Notifications.set_schedule(person, :yearly)
      assert %{notification_schedule: ["is invalid"]} = errors_on(changeset)
    end

    test "accepts a schedule as a string, as a form sends it" do
      person = person_fixture()

      assert {:ok, %{notification_schedule: :weekly}} =
               Notifications.set_schedule(person, "weekly")
    end

    test "rejects an unknown string" do
      person = person_fixture()

      assert {:error, %Ecto.Changeset{}} = Notifications.set_schedule(person, "zzq")
    end
  end

  describe "notify_new_entry/1 - owner posts" do
    test "notifies every eligible subscriber except the author" do
      owner = owner_fixture()
      sub_a = subscriber_fixture(:daily)
      sub_b = subscriber_fixture(:hourly)
      _opted_out = subscriber_fixture(:none)
      _unconfirmed = unconfirmed_person_fixture()

      checkin = checkin_fixture(%{author_uri: owner.uri})
      assert :ok = Notifications.notify_new_entry(checkin)

      assert [%Notification{type: :owner_entry}] = rows_for(sub_a.uri)
      assert [%Notification{type: :owner_entry}] = rows_for(sub_b.uri)
      assert rows_for(owner.uri) == []
    end

    test "does not notify opted-out or unconfirmed people" do
      owner = owner_fixture()
      opted_out = subscriber_fixture(:none)
      unconfirmed = unconfirmed_person_fixture()

      post = post_fixture(%{author_uri: owner.uri})
      assert :ok = Notifications.notify_new_entry(post)

      assert rows_for(opted_out.uri) == []
      assert rows_for(unconfirmed.uri) == []
    end

    test "does nothing for a non-owner author with no followers" do
      author = person_fixture()
      _sub = subscriber_fixture(:daily)

      post = post_fixture(%{author_uri: author.uri})
      assert :ok = Notifications.notify_new_entry(post)

      assert Repo.aggregate(Notification, :count) == 0
    end

    test "does nothing for an unpublished (draft) owner post" do
      owner = owner_fixture()
      _sub = subscriber_fixture(:daily)

      draft = draft_post_fixture(%{author_uri: owner.uri})
      assert :ok = Notifications.notify_new_entry(draft)

      assert Repo.aggregate(Notification, :count) == 0
    end
  end

  describe "notify_new_entry/1 - followed authors" do
    test "notifies local followers of any entry type" do
      author = person_fixture()
      follower = subscriber_fixture(:daily)
      insert_follow(follower.uri, author.uri)

      note = post_fixture(%{author_uri: author.uri})
      assert :ok = Notifications.notify_new_entry(note)

      assert [%Notification{type: :followed_entry}] = rows_for(follower.uri)
    end

    test "a follower who is also an owner gets exactly one row" do
      author = person_fixture()
      owner_follower = owner_fixture()
      {:ok, _} = Notifications.set_schedule(owner_follower, :daily)
      insert_follow(owner_follower.uri, author.uri)

      # author is NOT an owner, so owner_entry does not apply; only followed_entry
      post = post_fixture(%{author_uri: author.uri})
      assert :ok = Notifications.notify_new_entry(post)

      assert [%Notification{type: :followed_entry}] = rows_for(owner_follower.uri)
    end

    test "a followers-only entry notifies followers, not every subscriber" do
      owner = owner_fixture()
      follower = subscriber_fixture(:daily)
      stranger = subscriber_fixture(:daily)
      insert_follow(follower.uri, owner.uri)

      checkin = checkin_fixture(%{author_uri: owner.uri, visibility: :followers})
      assert :ok = Notifications.notify_new_entry(checkin)

      assert [%Notification{type: :followed_entry}] = rows_for(follower.uri)
      assert rows_for(stranger.uri) == []
    end

    test "an instance entry notifies every subscriber" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)

      checkin = checkin_fixture(%{author_uri: owner.uri, visibility: :instance})
      assert :ok = Notifications.notify_new_entry(checkin)

      assert [%Notification{type: :owner_entry}] = rows_for(sub.uri)
    end

    test "owner author who is also followed yields a single owner_entry row" do
      owner = owner_fixture()
      follower = subscriber_fixture(:daily)
      insert_follow(follower.uri, owner.uri)

      checkin = checkin_fixture(%{author_uri: owner.uri})
      assert :ok = Notifications.notify_new_entry(checkin)

      assert [%Notification{type: :owner_entry}] = rows_for(follower.uri)
    end

    test "Alice following owner Bob gets exactly one row for Bob's post" do
      bob = owner_fixture()
      {:ok, bob} = People.set_person_role(bob, :owner)
      alice = subscriber_fixture(:daily)
      insert_follow(alice.uri, bob.uri)

      post = post_fixture(%{author_uri: bob.uri, name: "Bob goes to Rome"})
      assert :ok = Notifications.notify_new_entry(post)

      assert [%Notification{type: :owner_entry, subject_uri: subject}] = rows_for(alice.uri)
      assert subject == post.uri
    end
  end

  describe "notify_like/1" do
    setup do
      author = person_fixture()
      liker = person_fixture()
      checkin = checkin_fixture(%{author_uri: author.uri})
      {:ok, author} = Notifications.set_schedule(author, :daily)
      %{author: author, liker: liker, checkin: checkin}
    end

    test "notifies the liked entry's author, not the liker", ctx do
      like = %Like{
        like_uri: "https://example.com/likes/1",
        author_uri: ctx.liker.uri,
        object_uri: ctx.checkin.uri
      }

      assert :ok = Notifications.notify_like(like)

      assert [%Notification{type: :like, summary: summary, url: url}] = rows_for(ctx.author.uri)
      assert summary =~ "liked a post in a conversation you're part of"
      assert url == ctx.checkin.url
      assert rows_for(ctx.liker.uri) == []
    end

    test "notifies every ancestor author when a descendant comment is liked", ctx do
      commenter = person_fixture()
      {:ok, commenter} = Notifications.set_schedule(commenter, :daily)

      comment =
        insert_note(%{
          author_uri: commenter.uri,
          in_reply_to_uri: ctx.checkin.uri,
          context: ctx.checkin.context
        })

      like = %Like{
        like_uri: "https://example.com/likes/2",
        author_uri: ctx.liker.uri,
        object_uri: comment.uri
      }

      assert :ok = Notifications.notify_like(like)

      assert [%Notification{}] = rows_for(commenter.uri)
      assert [%Notification{}] = rows_for(ctx.author.uri)
    end

    test "is a no-op and never raises when the liked object does not exist", ctx do
      like = %Like{
        like_uri: "https://example.com/likes/3",
        author_uri: ctx.liker.uri,
        object_uri: "https://example.com/entries/missing"
      }

      assert :ok = Notifications.notify_like(like)
      assert Repo.aggregate(Notification, :count) == 0
    end

    test "two different likes on the same entry yield one row for the author", ctx do
      other_liker = person_fixture()

      like_a = %Like{
        like_uri: "https://example.com/likes/a",
        author_uri: ctx.liker.uri,
        object_uri: ctx.checkin.uri
      }

      like_b = %Like{
        like_uri: "https://example.com/likes/b",
        author_uri: other_liker.uri,
        object_uri: ctx.checkin.uri
      }

      assert :ok = Notifications.notify_like(like_a)
      assert :ok = Notifications.notify_like(like_b)

      assert [%Notification{subject_uri: subject}] = rows_for(ctx.author.uri)
      assert subject == ctx.checkin.uri
    end

    test "logs a warning and does not raise when a row fails to insert", ctx do
      # note.uri is the subject_uri; nil trips the changeset's validate_required,
      # while in_reply_to_uri still resolves so there is a recipient to emit for.
      note = %Entry{
        uri: nil,
        author_uri: "https://remote.example.com/users/x",
        in_reply_to_uri: ctx.checkin.uri
      }

      log =
        capture_log(fn ->
          assert :ok = Notifications.notify_reply(note)
        end)

      assert log =~ "notification emit failed"
      assert log =~ "type=reply"
      assert log =~ "recipient=#{ctx.author.uri}"
      assert Repo.aggregate(Notification, :count) == 0
    end
  end

  describe "notify_reply/1" do
    test "notifies ancestor authors and root companions, not the replier" do
      author = subscriber_fixture(:daily)
      commenter = subscriber_fixture(:daily)
      companion = subscriber_fixture(:daily)
      replier = person_fixture()

      checkin = checkin_fixture(%{author_uri: author.uri})
      Repo.insert!(companion_row(checkin.uri, companion.uri))

      comment =
        insert_note(%{
          author_uri: commenter.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      reply =
        insert_note(%{
          author_uri: replier.uri,
          in_reply_to_uri: comment.uri,
          context: checkin.context
        })

      assert :ok = Notifications.notify_reply(reply)

      assert [%Notification{type: :reply, summary: summary}] = rows_for(author.uri)
      assert summary =~ "replied in a conversation you're part of"
      assert [%Notification{type: :reply}] = rows_for(commenter.uri)
      assert [%Notification{type: :reply}] = rows_for(companion.uri)
      assert rows_for(replier.uri) == []
    end

    test "notifies people who liked an entry in the thread" do
      root_author = subscriber_fixture(:daily)
      root_liker = subscriber_fixture(:daily)
      descendant_liker = subscriber_fixture(:daily)
      replier = person_fixture()

      checkin = checkin_fixture(%{author_uri: root_author.uri})

      comment =
        insert_note(%{
          author_uri: root_author.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      Likes.like_entry(person_scope_fixture(root_liker), checkin.uri, "UTC")
      Likes.like_entry(person_scope_fixture(descendant_liker), comment.uri, "UTC")

      reply =
        insert_note(%{
          author_uri: replier.uri,
          in_reply_to_uri: comment.uri,
          context: checkin.context
        })

      assert :ok = Notifications.notify_reply(reply)

      assert [%Notification{type: :reply}] = rows_for(root_liker.uri)
      assert [%Notification{type: :reply}] = rows_for(descendant_liker.uri)
    end

    test "a liker who is also the replier is not self-notified" do
      root_author = subscriber_fixture(:daily)
      liker_replier = person_fixture()

      checkin = checkin_fixture(%{author_uri: root_author.uri})
      Likes.like_entry(person_scope_fixture(liker_replier), checkin.uri, "UTC")

      reply =
        insert_note(%{
          author_uri: liker_replier.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      assert :ok = Notifications.notify_reply(reply)
      assert rows_for(liker_replier.uri) == []
    end

    test "with no in_reply_to_uri it does nothing" do
      author = person_fixture()

      note = %Entry{
        uri: "https://example.com/notes/x",
        author_uri: author.uri,
        in_reply_to_uri: nil
      }

      assert :ok = Notifications.notify_reply(note)
      assert Repo.aggregate(Notification, :count) == 0
    end

    test "with a parent uri that does not exist it does nothing" do
      author = person_fixture()

      note = %Entry{
        uri: "https://example.com/notes/y",
        author_uri: author.uri,
        in_reply_to_uri: "https://example.com/notes/missing"
      }

      assert :ok = Notifications.notify_reply(note)
      assert Repo.aggregate(Notification, :count) == 0
    end

    test "excludes ancestor authors who are remote" do
      remote_author_uri = "https://remote.example.com/users/rae"
      commenter = subscriber_fixture(:daily)
      replier = person_fixture()

      checkin = checkin_fixture(%{author_uri: remote_author_uri})

      comment =
        insert_note(%{
          author_uri: commenter.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      reply =
        insert_note(%{
          author_uri: replier.uri,
          in_reply_to_uri: comment.uri,
          context: checkin.context
        })

      assert :ok = Notifications.notify_reply(reply)

      assert rows_for(remote_author_uri) == []
      assert [%Notification{}] = rows_for(commenter.uri)
    end

    test "stops walking the ancestor chain at the configured depth limit" do
      Application.put_env(:revix, :notification_ancestor_depth_limit, 1)
      on_exit(fn -> Application.delete_env(:revix, :notification_ancestor_depth_limit) end)

      root_author = subscriber_fixture(:daily)
      mid_author = subscriber_fixture(:daily)
      replier = person_fixture()

      checkin = checkin_fixture(%{author_uri: root_author.uri})

      mid =
        insert_note(%{
          author_uri: mid_author.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      reply =
        insert_note(%{
          author_uri: replier.uri,
          in_reply_to_uri: mid.uri,
          context: checkin.context
        })

      assert :ok = Notifications.notify_reply(reply)

      # depth 0 = mid (notified); depth 1 hits the limit, so root_author is not reached
      assert [%Notification{}] = rows_for(mid_author.uri)
      assert rows_for(root_author.uri) == []
    end
  end

  describe "notify_registration/1" do
    test "notifies owners only, not the new person or non-owners" do
      owner = owner_fixture()
      {:ok, _} = Notifications.set_schedule(owner, :daily)
      _regular = subscriber_fixture(:daily)
      newcomer = person_fixture()

      assert :ok = Notifications.notify_registration(newcomer)

      assert [%Notification{type: :registration}] = rows_for(owner.uri)
      assert rows_for(newcomer.uri) == []
    end
  end

  describe "companion tag notifications" do
    test "notify_companion_tag notifies a tagged subscriber on a published entry" do
      author = person_fixture()
      companion = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri, name: "Lunch"})
      ep = Repo.insert!(companion_row(checkin.uri, companion.uri))

      assert :ok = Notifications.notify_companion_tag(ep)

      assert [%Notification{type: :companion_tag, summary: summary, url: url}] =
               rows_for(companion.uri)

      assert summary =~ "tagged you on a check-in"
      assert url == checkin.url
    end

    test "notify_companion_tag does nothing for an entry past the push window" do
      author = person_fixture()
      companion = subscriber_fixture(:daily)

      checkin =
        checkin_fixture(%{
          author_uri: author.uri,
          published_at_utc: DateTime.add(DateTime.utc_now(:second), -31 * 86_400)
        })

      ep = Repo.insert!(companion_row(checkin.uri, companion.uri))

      assert :ok = Notifications.notify_companion_tag(ep)
      assert rows_for(companion.uri) == []
    end

    test "notify_companion_tag does nothing while the entry is a draft" do
      author = person_fixture()
      companion = subscriber_fixture(:daily)
      draft = draft_post_fixture(%{author_uri: author.uri})
      ep = Repo.insert!(companion_row(draft.uri, companion.uri))

      assert :ok = Notifications.notify_companion_tag(ep)
      assert rows_for(companion.uri) == []
    end

    test "notify_entry_companions fans out to a companion attached before publication" do
      author = person_fixture()
      companion = subscriber_fixture(:daily)
      # A draft has no companion_tag row (gate); once published, the fan-out
      # picks up the pre-existing association.
      draft = draft_post_fixture(%{author_uri: author.uri, name: "Trip notes"})
      draft_ep = Repo.insert!(companion_row(draft.uri, companion.uri))
      assert :ok = Notifications.notify_companion_tag(draft_ep)
      assert rows_for(companion.uri) == []

      published =
        draft
        |> Ecto.Changeset.change(
          published_at_utc: DateTime.utc_now(:second),
          published_at_local: NaiveDateTime.utc_now(:second),
          published_tz: "America/New_York"
        )
        |> Repo.update!()

      assert :ok = Notifications.notify_entry_companions(published)
      assert [%Notification{type: :companion_tag}] = rows_for(companion.uri)
    end

    test "tag-then-publish yields exactly one row (idempotent emit)" do
      author = person_fixture()
      companion = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})
      ep = Repo.insert!(companion_row(checkin.uri, companion.uri))

      assert :ok = Notifications.notify_companion_tag(ep)
      assert :ok = Notifications.notify_entry_companions(checkin)

      assert [%Notification{type: :companion_tag}] = rows_for(companion.uri)
    end

    test "the author tagging themselves is not notified" do
      author = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})
      ep = Repo.insert!(companion_row(checkin.uri, author.uri))

      assert :ok = Notifications.notify_companion_tag(ep)
      assert rows_for(author.uri) == []
    end

    test "an opted-out, remote, or unconfirmed companion gets no row" do
      author = person_fixture()
      opted_out = subscriber_fixture(:none)
      unconfirmed = unconfirmed_person_fixture()
      checkin = checkin_fixture(%{author_uri: author.uri})

      for target <- [opted_out, unconfirmed] do
        ep = Repo.insert!(companion_row(checkin.uri, target.uri))
        assert :ok = Notifications.notify_companion_tag(ep)
        assert rows_for(target.uri) == []
      end
    end

    test "notify_companion_tag on a missing entry returns :ok" do
      companion = subscriber_fixture(:daily)
      ep = companion_row("https://example.com/checkins/missing", companion.uri)

      assert :ok = Notifications.notify_companion_tag(ep)
      assert rows_for(companion.uri) == []
    end

    test "retract_companion_tag deletes a pending row but leaves a sent one" do
      author = person_fixture()
      pending_sub = subscriber_fixture(:daily)
      sent_sub = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})

      pending = Repo.insert!(companion_row(checkin.uri, pending_sub.uri))
      sent = Repo.insert!(companion_row(checkin.uri, sent_sub.uri))
      assert :ok = Notifications.notify_companion_tag(pending)
      assert :ok = Notifications.notify_companion_tag(sent)

      Repo.update_all(
        from(n in Notification, where: n.recipient_uri == ^sent_sub.uri),
        set: [sent_at: DateTime.utc_now(:second)]
      )

      assert :ok = Notifications.retract_companion_tag(checkin.uri, pending_sub.uri)
      assert :ok = Notifications.retract_companion_tag(checkin.uri, sent_sub.uri)

      assert rows_for(pending_sub.uri) == []
      assert [%Notification{}] = rows_for(sent_sub.uri)
    end

    test "retract_companion_tag with no matching row is a no-op returning :ok" do
      assert :ok =
               Notifications.retract_companion_tag(
                 "https://example.com/checkins/x",
                 "https://example.com/people/y"
               )
    end
  end

  describe "self-exclusion — user A never receives a notification they initiated" do
    test "an owner publishing their own post is not notified about it" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)
      {:ok, owner} = Notifications.set_schedule(owner, :daily)
      _other_sub = subscriber_fixture(:daily)

      post = post_fixture(%{author_uri: owner.uri})
      assert :ok = Notifications.notify_new_entry(post)

      assert rows_for(owner.uri) == []
    end

    test "an author who follows themselves is not notified about their own entry" do
      author = subscriber_fixture(:daily)
      # a self-follow should never produce a self-notification
      insert_follow(author.uri, author.uri)

      post = post_fixture(%{author_uri: author.uri})
      assert :ok = Notifications.notify_new_entry(post)

      assert rows_for(author.uri) == []
    end

    test "liking your own entry produces no notification for you" do
      author = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})

      like = %Like{
        like_uri: "https://example.com/likes/self",
        author_uri: author.uri,
        object_uri: checkin.uri
      }

      assert :ok = Notifications.notify_like(like)
      assert rows_for(author.uri) == []
    end

    test "liking a descendant of your own entry does not notify you as an ancestor author" do
      author = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})

      # the author comments on their own checkin, then likes that comment
      own_comment =
        insert_note(%{
          author_uri: author.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      like = %Like{
        like_uri: "https://example.com/likes/self-descendant",
        author_uri: author.uri,
        object_uri: own_comment.uri
      }

      assert :ok = Notifications.notify_like(like)
      assert rows_for(author.uri) == []
    end

    test "replying in your own thread produces no notification for you" do
      author = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})

      own_reply =
        insert_note(%{
          author_uri: author.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      assert :ok = Notifications.notify_reply(own_reply)
      assert rows_for(author.uri) == []
    end

    test "a companion replying on a thread they are tagged in is not self-notified" do
      author = subscriber_fixture(:daily)
      companion = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})
      Repo.insert!(companion_row(checkin.uri, companion.uri))

      companion_reply =
        insert_note(%{
          author_uri: companion.uri,
          in_reply_to_uri: checkin.uri,
          context: checkin.context
        })

      assert :ok = Notifications.notify_reply(companion_reply)

      assert rows_for(companion.uri) == []
      assert [%Notification{type: :reply}] = rows_for(author.uri)
    end

    test "an owner completing their own registration is not notified about it" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)
      {:ok, owner} = Notifications.set_schedule(owner, :daily)

      assert :ok = Notifications.notify_registration(owner)
      assert rows_for(owner.uri) == []
    end
  end

  describe "summary rendering" do
    test "owner_entry summary includes the post title and a body excerpt" do
      owner = owner_fixture(%{email: unique_person_email()})
      {:ok, owner} = People.set_person_role(owner, :owner)
      sub = subscriber_fixture(:daily)

      post =
        post_fixture(%{
          author_uri: owner.uri,
          name: "My Trip",
          content: "Rome was incredible for the food alone."
        })

      assert :ok = Notifications.notify_new_entry(post)

      assert [%Notification{summary: summary}] = rows_for(sub.uri)
      assert summary =~ "published a post: My Trip — Rome was incredible for the food alone."
    end

    test "owner_entry summary renders typographic punctuation in the body excerpt" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)
      sub = subscriber_fixture(:daily)

      post = post_fixture(%{author_uri: owner.uri, content: ~s(Getting --- "toasty!")})
      assert :ok = Notifications.notify_new_entry(post)

      assert [%Notification{summary: summary}] = rows_for(sub.uri)
      assert summary =~ "published a post: Getting — “toasty!”"
      refute summary =~ "---"
    end

    test "owner_entry summary uses just the title when a post has no body" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)
      sub = subscriber_fixture(:daily)

      post = post_fixture(%{author_uri: owner.uri, name: "Weeknotes 14", content: nil})
      assert :ok = Notifications.notify_new_entry(post)

      assert [%Notification{summary: summary}] = rows_for(sub.uri)
      assert summary =~ "published a post: Weeknotes 14"
      refute summary =~ "—"
    end

    test "owner_entry summary uses a body excerpt for a title-less checkin, or the bare noun" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)
      sub_a = subscriber_fixture(:daily)

      with_content = checkin_fixture(%{author_uri: owner.uri, content: "great espresso downtown"})
      assert :ok = Notifications.notify_new_entry(with_content)
      assert [%Notification{summary: s1}] = rows_for(sub_a.uri)
      assert s1 =~ "published a check-in: great espresso downtown"

      sub_b = subscriber_fixture(:daily)
      blank = checkin_fixture(%{author_uri: owner.uri, content: nil})
      assert :ok = Notifications.notify_new_entry(blank)
      assert [%Notification{summary: s2}] = rows_for(sub_b.uri)
      assert String.ends_with?(s2, "published a check-in")
    end

    test "checkin summary is prefixed with the place name" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)
      sub = subscriber_fixture(:daily)

      place = place_fixture(%{name: "Blue Bottle Coffee"})

      checkin =
        checkin_fixture(%{
          author_uri: owner.uri,
          place_uri: place.uri,
          content: "third time this week"
        })

      assert :ok = Notifications.notify_new_entry(checkin)

      assert [%Notification{summary: summary}] = rows_for(sub.uri)
      assert summary =~ "published a check-in: Blue Bottle Coffee — third time this week"
    end

    test "like summary falls back to the URI when the actor is unknown" do
      author = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})

      like = %Like{
        like_uri: "https://example.com/likes/unknown",
        author_uri: "https://remote.example.com/users/ghost",
        object_uri: checkin.uri
      }

      assert :ok = Notifications.notify_like(like)
      assert [%Notification{summary: summary}] = rows_for(author.uri)
      assert summary =~ "ghost"
    end

    test "author name falls back to username when display_name is blank" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)

      {:ok, _} =
        owner |> Ecto.Changeset.change(display_name: nil, username: "bobby") |> Repo.update()

      sub = subscriber_fixture(:daily)

      post = post_fixture(%{author_uri: owner.uri, name: "Trip"})
      assert :ok = Notifications.notify_new_entry(post)

      assert [%Notification{summary: summary}] = rows_for(sub.uri)
      assert summary =~ "bobby"
    end

    test "snippet is omitted when the content renders to an empty snippet" do
      owner = owner_fixture()
      {:ok, owner} = People.set_person_role(owner, :owner)
      sub = subscriber_fixture(:daily)

      # a fenced code block yields no snippet text from Snippet.snippify/2
      code_only = checkin_fixture(%{author_uri: owner.uri, name: nil, content: "```\ncode\n```"})
      assert :ok = Notifications.notify_new_entry(code_only)

      assert [%Notification{summary: summary}] = rows_for(sub.uri)
      assert summary =~ "published a check-in"
      refute summary =~ ": "
    end

    test "like url is the liked entry's human URL" do
      author = subscriber_fixture(:daily)

      checkin =
        checkin_fixture(%{
          author_uri: author.uri,
          url: "https://example.com/checkins/pretty-slug"
        })

      like = %Like{
        like_uri: "https://example.com/likes/1",
        author_uri: "https://remote.example.com/users/x",
        object_uri: checkin.uri
      }

      assert :ok = Notifications.notify_like(like)

      assert [%Notification{url: "https://example.com/checkins/pretty-slug"}] =
               rows_for(author.uri)
    end
  end

  describe "refresh_entry_notifications/1" do
    defp edit_entry(entry, changes) do
      entry |> Ecto.Changeset.change(changes) |> Repo.update!()
    end

    defp mark_sent(%Notification{id: id}) do
      Repo.update_all(from(n in Notification, where: n.id == ^id),
        set: [sent_at: DateTime.utc_now(:second)]
      )
    end

    test "rewrites a pending owner_entry summary with the edited title and body" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      post = post_fixture(%{author_uri: owner.uri, name: "Old Title", content: "old body"})
      :ok = Notifications.notify_new_entry(post)

      edited = edit_entry(post, %{name: "New Title", content: "new body"})
      assert :ok = Notifications.refresh_entry_notifications(edited)

      assert [%Notification{type: :owner_entry, summary: summary}] = rows_for(sub.uri)
      assert summary =~ "published a post: New Title — new body"
      refute summary =~ "Old Title"
      refute summary =~ "old body"
    end

    test "rewrites a pending followed_entry summary, keeping its verb" do
      author = person_fixture()
      follower = subscriber_fixture(:daily)
      insert_follow(follower.uri, author.uri)
      post = post_fixture(%{author_uri: author.uri, name: "Before"})
      :ok = Notifications.notify_new_entry(post)

      assert :ok = Notifications.refresh_entry_notifications(edit_entry(post, %{name: "After"}))

      assert [%Notification{type: :followed_entry, summary: summary}] = rows_for(follower.uri)
      assert summary =~ "posted a post: After"
      refute summary =~ "published a"
    end

    test "rewrites a pending companion_tag summary, keeping its verb" do
      author = person_fixture()
      companion = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri, name: "Lunch"})
      ep = Repo.insert!(companion_row(checkin.uri, companion.uri))
      :ok = Notifications.notify_companion_tag(ep)

      assert :ok =
               Notifications.refresh_entry_notifications(edit_entry(checkin, %{name: "Dinner"}))

      assert [%Notification{type: :companion_tag, summary: summary}] = rows_for(companion.uri)
      assert summary =~ "tagged you on a check-in: Dinner"
      refute summary =~ "Lunch"
    end

    test "picks up a checkin's new place name" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      old_place = place_fixture(%{name: "Old Cafe"})
      new_place = place_fixture(%{name: "New Cafe"})
      checkin = checkin_fixture(%{author_uri: owner.uri, place_uri: old_place.uri})
      :ok = Notifications.notify_new_entry(checkin)

      edited = edit_entry(checkin, %{place_uri: new_place.uri})
      assert :ok = Notifications.refresh_entry_notifications(edited)

      assert [%Notification{summary: summary}] = rows_for(sub.uri)
      assert summary =~ "published a check-in: New Cafe"
      refute summary =~ "Old Cafe"
    end

    test "rewrites the url to the entry's current url" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      post = post_fixture(%{author_uri: owner.uri})
      :ok = Notifications.notify_new_entry(post)

      edited = edit_entry(post, %{url: "https://example.com/posts/renamed-slug"})
      assert :ok = Notifications.refresh_entry_notifications(edited)

      assert [%Notification{url: "https://example.com/posts/renamed-slug"}] = rows_for(sub.uri)
    end

    test "leaves already-sent rows untouched" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      post = post_fixture(%{author_uri: owner.uri, name: "Sent Title"})
      :ok = Notifications.notify_new_entry(post)
      [row] = rows_for(sub.uri)
      mark_sent(row)

      edited = edit_entry(post, %{name: "Too Late", url: "https://example.com/posts/new"})
      assert :ok = Notifications.refresh_entry_notifications(edited)

      assert [%Notification{summary: summary, url: url}] = rows_for(sub.uri)
      assert summary == row.summary
      assert url == row.url
    end

    test "leaves like and reply rows about the same subject untouched" do
      post = post_fixture(%{name: "Original"})

      like =
        notification_fixture(%{type: :like, subject_uri: post.uri, summary: "Ada liked a post"})

      reply =
        notification_fixture(%{type: :reply, subject_uri: post.uri, summary: "Bo commented"})

      log =
        capture_log(fn ->
          assert :ok =
                   Notifications.refresh_entry_notifications(edit_entry(post, %{name: "Edited"}))
        end)

      refute log =~ "notification refresh crashed"
      assert Repo.get!(Notification, like.id).summary == "Ada liked a post"
      assert Repo.get!(Notification, like.id).url == like.url
      assert Repo.get!(Notification, reply.id).summary == "Bo commented"
    end

    test "leaves rows about other entries untouched" do
      post = post_fixture(%{name: "This One"})

      other =
        notification_fixture(%{
          type: :owner_entry,
          subject_uri: "https://example.com/posts/other",
          summary: "Someone published a post: Other"
        })

      assert :ok = Notifications.refresh_entry_notifications(post)

      assert Repo.get!(Notification, other.id).summary == "Someone published a post: Other"
      assert Repo.get!(Notification, other.id).url == other.url
    end

    test "refreshes every recipient's row" do
      owner = owner_fixture()
      sub_a = subscriber_fixture(:daily)
      sub_b = subscriber_fixture(:weekly)
      post = post_fixture(%{author_uri: owner.uri, name: "Before"})
      :ok = Notifications.notify_new_entry(post)

      assert :ok = Notifications.refresh_entry_notifications(edit_entry(post, %{name: "After"}))

      for sub <- [sub_a, sub_b] do
        assert [%Notification{summary: summary}] = rows_for(sub.uri)
        assert summary =~ "published a post: After"
      end
    end

    test "keeps inserted_at, so the settling lag is not restarted" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      post = post_fixture(%{author_uri: owner.uri})
      :ok = Notifications.notify_new_entry(post)
      [row] = rows_for(sub.uri)
      backdate_notification(row, 90)
      [backdated] = rows_for(sub.uri)

      assert :ok = Notifications.refresh_entry_notifications(edit_entry(post, %{name: "New"}))

      assert [%Notification{inserted_at: inserted_at}] = rows_for(sub.uri)
      assert inserted_at == backdated.inserted_at
    end

    test "returns :ok when the entry has no notifications" do
      assert :ok = Notifications.refresh_entry_notifications(post_fixture())
    end

    test "logs and returns :ok instead of raising when the refresh fails" do
      post = post_fixture()

      log =
        capture_log(fn ->
          assert :ok = Notifications.refresh_entry_notifications(%{post | uri: nil})
        end)

      assert log =~ "notification refresh crashed"
    end
  end

  describe "retract_actor_notifications/1" do
    test "drops the actor's unsent notifications and keeps the rest" do
      actor = "https://blocked.test/users/eve"
      pending = notification_fixture(%{actor_uri: actor})
      sent = notification_fixture(%{actor_uri: actor, sent_at: ~U[2026-01-01 00:00:00Z]})
      other = notification_fixture(%{actor_uri: "https://ok.test/users/a"})

      assert :ok = Notifications.retract_actor_notifications(actor)

      refute Repo.get(Notification, pending.id)
      assert Repo.get(Notification, sent.id)
      assert Repo.get(Notification, other.id)
    end

    test "logs and returns :ok instead of raising when the retract fails" do
      log =
        capture_log(fn ->
          # Postgres rejects a NUL byte in text, so the delete raises.
          assert :ok = Notifications.retract_actor_notifications("https://bad.test/\0")
        end)

      assert log =~ "notification retract crashed"
    end
  end

  describe "retract_entry_notifications/1" do
    test "drops a deleted post's pending owner_entry and followed_entry rows" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      follower = subscriber_fixture(:daily)
      insert_follow(follower.uri, owner.uri)
      author = person_fixture()
      insert_follow(follower.uri, author.uri)

      owner_post = post_fixture(%{author_uri: owner.uri})
      followed_post = post_fixture(%{author_uri: author.uri})
      :ok = Notifications.notify_new_entry(owner_post)
      :ok = Notifications.notify_new_entry(followed_post)
      assert [%Notification{type: :owner_entry}] = rows_for(sub.uri)

      assert :ok = Notifications.retract_entry_notifications([owner_post.uri])
      assert :ok = Notifications.retract_entry_notifications([followed_post.uri])

      assert rows_for(sub.uri) == []
      assert rows_for(follower.uri) == []
    end

    test "drops a deleted checkin's pending owner_entry and companion_tag rows" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      companion = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: owner.uri})
      ep = Repo.insert!(companion_row(checkin.uri, companion.uri))
      :ok = Notifications.notify_new_entry(checkin)
      :ok = Notifications.notify_companion_tag(ep)

      assert [%Notification{type: :companion_tag}] =
               companion.uri |> rows_for() |> only(:companion_tag)

      assert :ok = Notifications.retract_entry_notifications([checkin.uri])

      assert rows_for(sub.uri) == []
      assert rows_for(companion.uri) == []
    end

    test "drops pending like rows about the deleted entry" do
      post = post_fixture()
      like = notification_fixture(%{type: :like, subject_uri: post.uri})

      assert :ok = Notifications.retract_entry_notifications([post.uri])

      refute Repo.get(Notification, like.id)
    end

    test "drops a deleted comment's pending reply and like rows" do
      author = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: author.uri})
      commenter = person_fixture()
      note = note_for(checkin, commenter.uri)
      :ok = Notifications.notify_reply(note)
      assert [%Notification{type: :reply}] = rows_for(author.uri)
      like = notification_fixture(%{type: :like, subject_uri: note.uri})

      assert :ok = Notifications.retract_entry_notifications([note.uri])

      assert rows_for(author.uri) == []
      refute Repo.get(Notification, like.id)
    end

    test "drops rows for several entries at once" do
      a = notification_fixture(%{type: :reply, subject_uri: "https://remote.example.com/notes/a"})
      b = notification_fixture(%{type: :reply, subject_uri: "https://remote.example.com/notes/b"})
      kept = notification_fixture(%{type: :reply})

      assert :ok =
               Notifications.retract_entry_notifications([a.subject_uri, b.subject_uri])

      refute Repo.get(Notification, a.id)
      refute Repo.get(Notification, b.id)
      assert Repo.get(Notification, kept.id)
    end

    test "returns :ok and drops nothing for an empty list" do
      kept = notification_fixture()

      assert :ok = Notifications.retract_entry_notifications([])

      assert Repo.get(Notification, kept.id)
    end

    test "keeps rows that were already sent" do
      post = post_fixture()

      sent =
        notification_fixture(%{
          type: :owner_entry,
          subject_uri: post.uri,
          sent_at: DateTime.utc_now(:second)
        })

      assert :ok = Notifications.retract_entry_notifications([post.uri])

      assert Repo.get(Notification, sent.id)
    end

    test "keeps rows about other entries" do
      post = post_fixture()
      other = notification_fixture(%{type: :owner_entry})

      assert :ok = Notifications.retract_entry_notifications([post.uri])

      assert Repo.get(Notification, other.id)
    end

    test "returns :ok when the entry has no notifications" do
      assert :ok = Notifications.retract_entry_notifications([checkin_fixture().uri])
    end

    test "logs and returns :ok instead of raising when the retract fails" do
      log =
        capture_log(fn ->
          assert :ok = Notifications.retract_entry_notifications([123])
        end)

      assert log =~ "notification retract crashed"
    end
  end

  describe "emit idempotency" do
    test "calling the same notification twice inserts one row" do
      owner = owner_fixture()
      sub = subscriber_fixture(:daily)
      checkin = checkin_fixture(%{author_uri: owner.uri})

      assert :ok = Notifications.notify_new_entry(checkin)
      assert :ok = Notifications.notify_new_entry(checkin)

      assert [%Notification{}] = rows_for(sub.uri)
    end
  end

  describe "Digests.deliver/3" do
    setup do
      put_send_offset(0)
      sub = subscriber_fixture(:daily)
      # Drain auth emails delivered to the test process during fixture setup.
      flush_emails()
      %{sub: sub}
    end

    test "builds one email covering all pending rows and stamps them", %{sub: sub} do
      n1 =
        notification_fixture(%{
          recipient_uri: sub.uri,
          type: :like,
          summary: "Ada liked your post"
        })

      n2 = notification_fixture(%{recipient_uri: sub.uri, type: :reply, summary: "Bo commented"})

      summary =
        Notifications.Digests.deliver(:daily, DateTime.utc_now(),
          settings_url: "https://example.com/settings/notifications",
          site_title: "Revix"
        )

      assert summary == %{sent: 1, skipped: 0}

      assert_email_sent(fn email ->
        assert {"", sub.email} in email.to
        assert email.subject == "Revix activity digest"
        assert email.text_body =~ "Ada liked your post"
        assert email.text_body =~ "Bo commented"
        refute email.text_body =~ "====="
        assert email.html_body =~ ~s(<html lang="en">)
        assert email.html_body =~ "<title>Revix activity digest</title>"
        assert email.html_body =~ "Ada liked your post"

        assert {:ok, "<https://example.com/settings/notifications>"} =
                 Map.fetch(email.headers, "List-Unsubscribe")

        assert :error = Map.fetch(email.headers, "List-Unsubscribe-Post")
      end)

      assert Repo.get!(Notification, n1.id).sent_at != nil
      assert Repo.get!(Notification, n2.id).sent_at != nil
    end

    test "lists entries by when they started, not when they were published", %{sub: sub} do
      # Published (and notified) first, but started last.
      late = checkin_fixture(%{starts_at_utc: ~U[2026-11-20 18:00:00Z]})
      early = checkin_fixture(%{starts_at_utc: ~U[2026-11-20 09:00:00Z]})

      # A post has no start time, so it sorts by when it was published.
      post = post_fixture(%{published_at_utc: ~U[2026-11-20 12:00:00Z]})

      digest_row(sub, :owner_entry, late.uri, "Evening checkin", ~U[2026-11-21 08:00:00Z])
      digest_row(sub, :owner_entry, post.uri, "Midday post", ~U[2026-11-21 08:01:00Z])
      digest_row(sub, :owner_entry, early.uri, "Morning checkin", ~U[2026-11-21 08:02:00Z])

      flush_emails()
      Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        assert summaries_in_order(email.text_body, [
                 "Morning checkin",
                 "Midday post",
                 "Evening checkin"
               ])
      end)
    end

    test "an entry row with no matching entry sorts by when it was created", %{sub: sub} do
      checkin = checkin_fixture(%{starts_at_utc: ~U[2026-11-20 09:00:00Z]})
      unknown = "https://example.com/checkins/not-stored"

      digest_row(sub, :owner_entry, unknown, "Unknown entry", ~U[2026-11-21 07:00:00Z])
      digest_row(sub, :owner_entry, checkin.uri, "Morning checkin", ~U[2026-11-21 08:00:00Z])

      flush_emails()
      Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        assert summaries_in_order(email.text_body, ["Morning checkin", "Unknown entry"])
      end)
    end

    test "sorts tagged entries by start time too", %{sub: sub} do
      late = checkin_fixture(%{starts_at_utc: ~U[2026-11-20 18:00:00Z]})
      early = checkin_fixture(%{starts_at_utc: ~U[2026-11-20 09:00:00Z]})

      digest_row(sub, :companion_tag, late.uri, "Tagged late", ~U[2026-11-21 08:00:00Z])
      digest_row(sub, :companion_tag, early.uri, "Tagged early", ~U[2026-11-21 08:01:00Z])

      flush_emails()
      Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        assert summaries_in_order(email.text_body, ["Tagged early", "Tagged late"])
      end)
    end

    test "heads reply notifications Replies", %{sub: sub} do
      checkin = checkin_fixture()
      digest_row(sub, :reply, checkin.uri, "Someone replied", ~U[2026-11-21 08:00:00Z])

      flush_emails()
      Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        email.text_body =~ "\nReplies\n" and email.html_body =~ "<h3>Replies</h3>"
      end)
    end

    test "keeps likes in the order they happened", %{sub: sub} do
      late = checkin_fixture(%{starts_at_utc: ~U[2026-11-20 18:00:00Z]})
      early = checkin_fixture(%{starts_at_utc: ~U[2026-11-20 09:00:00Z]})

      digest_row(sub, :like, late.uri, "First like", ~U[2026-11-21 08:00:00Z])
      digest_row(sub, :like, early.uri, "Second like", ~U[2026-11-21 08:01:00Z])

      flush_emails()
      Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        assert summaries_in_order(email.text_body, ["First like", "Second like"])
      end)
    end

    test "a post deleted before the send is left out of the digest", %{sub: sub} do
      owner = owner_fixture()
      flush_emails()
      Application.put_env(:revix, :notifications_impl, Revix.Notifications)

      post = post_fixture(%{author_uri: owner.uri, name: "Regrettable"})
      :ok = Notifications.notify_new_entry(post)
      assert [_] = rows_for(sub.uri)

      {:ok, _} = Revix.Entries.tombstone_entry(post)

      assert %{sent: 0} = Notifications.Digests.deliver(:daily, DateTime.utc_now())
      assert_no_email_sent()
    end

    test "a comment deleted before the send is left out of the digest", %{sub: sub} do
      checkin = checkin_fixture(%{author_uri: sub.uri})
      commenter = person_fixture()
      flush_emails()
      Application.put_env(:revix, :notifications_impl, Revix.Notifications)

      note = note_for(checkin, commenter.uri)
      :ok = Notifications.notify_reply(note)
      assert [%Notification{type: :reply}] = rows_for(sub.uri)

      {:ok, _} = Revix.Entries.tombstone_entry(note)

      assert %{sent: 0} = Notifications.Digests.deliver(:daily, DateTime.utc_now())
      assert_no_email_sent()
    end

    test "a checkin hard-deleted before the send is left out of the digest", %{sub: sub} do
      owner = owner_fixture()
      flush_emails()
      Application.put_env(:revix, :notifications_impl, Revix.Notifications)

      checkin = checkin_fixture(%{author_uri: owner.uri, content: "oops"})
      :ok = Notifications.notify_new_entry(checkin)
      assert [_] = rows_for(sub.uri)

      {:ok, _} = Revix.Entries.delete_entry(checkin)

      assert %{sent: 0} = Notifications.Digests.deliver(:daily, DateTime.utc_now())
      assert_no_email_sent()
    end

    test "an edit made before the send ships the edited snippet, not the original", %{sub: sub} do
      owner = owner_fixture()
      flush_emails()
      # Route the Entries update hook to the real context.
      Application.put_env(:revix, :notifications_impl, Revix.Notifications)

      post =
        post_fixture(%{author_uri: owner.uri, name: "Draft Thoughts", content: "first take"})

      :ok = Notifications.notify_new_entry(post)

      {:ok, _edited} =
        Revix.Entries.update_local_post(
          post,
          %{"name" => "Final Thoughts", "content" => "second take"},
          :owner,
          fn %{id: id} -> "https://example.com/posts/#{id}/final-thoughts" end
        )

      assert %{sent: 1} = Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        refute email.text_body =~ "Draft Thoughts"
        refute email.text_body =~ "first take"
        assert {"", sub.email} in email.to
        assert email.text_body =~ "Final Thoughts — second take"
        assert email.text_body =~ "/final-thoughts"
        assert email.html_body =~ "Final Thoughts — second take"
      end)
    end

    test "brands the From name with the site title when one is given", %{sub: sub} do
      notification_fixture(%{recipient_uri: sub.uri, summary: "Ada liked your post"})

      assert %{sent: 1} =
               Notifications.Digests.deliver(:daily, DateTime.utc_now(),
                 site_title: "Curt's Place"
               )

      assert_email_sent(fn email -> assert {"Curt's Place", _addr} = email.from end)
    end

    test "falls back to the default From name when no site title is given", %{sub: sub} do
      notification_fixture(%{recipient_uri: sub.uri, summary: "Ada liked your post"})

      assert %{sent: 1} = Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email -> assert {"Revix", _addr} = email.from end)
    end

    test "offers one-click unsubscribe when given an unsubscribe URL builder", %{sub: sub} do
      notification_fixture(%{recipient_uri: sub.uri, summary: "Ada liked your post"})

      assert %{sent: 1} =
               Notifications.Digests.deliver(:daily, DateTime.utc_now(),
                 settings_url: "https://example.com/settings/notifications",
                 unsubscribe_url_fn: &"https://example.com/unsub/#{&1}?a=1&b=2"
               )

      url = "https://example.com/unsub/#{sub.id}?a=1&b=2"

      assert_email_sent(fn email ->
        assert {:ok, "<#{url}>"} == Map.fetch(email.headers, "List-Unsubscribe")

        assert {:ok, "List-Unsubscribe=One-Click"} ==
                 Map.fetch(email.headers, "List-Unsubscribe-Post")

        assert email.text_body =~
                 "\nUnsubscribe: #{url}\nChange your notification frequency: https://example.com/settings"

        assert email.text_body =~
                 "Change your notification frequency: https://example.com/settings"

        assert email.html_body =~
                 ~s(<a href="https://example.com/unsub/#{sub.id}?a=1&amp;b=2">Unsubscribe</a>)

        assert email.html_body =~
                 ~s(Unsubscribe</a>. <a href="https://example.com/settings/notifications">)
      end)
    end

    test "escapes the site title in the HTML heading", %{sub: sub} do
      notification_fixture(%{recipient_uri: sub.uri, summary: "Ada liked your post"})

      assert %{sent: 1} =
               Notifications.Digests.deliver(:daily, DateTime.utc_now(), site_title: "A&B")

      assert_email_sent(fn email ->
        assert email.subject == "A&B activity digest"
        assert email.html_body =~ "<h2>A&amp;B activity digest</h2>"
      end)
    end

    test "omits the List-Unsubscribe header and link when no settings_url is given", %{sub: sub} do
      notification_fixture(%{recipient_uri: sub.uri, summary: "Ada liked your post", url: nil})

      assert %{sent: 1} = Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        assert :error = Map.fetch(email.headers, "List-Unsubscribe")
        assert :error = Map.fetch(email.headers, "List-Unsubscribe-Post")
        assert email.text_body =~ "Ada liked your post"
        assert email.subject == "Revix activity digest"

        assert email.text_body =~
                 "\n--\nChange your notification frequency in your account settings."

        refute email.text_body =~ "Unsubscribe:"
        refute email.html_body =~ ">Unsubscribe</a>"
        assert email.text_body =~ "account settings"
      end)
    end

    test "renders every notification type in one digest", %{sub: sub} do
      for type <- [:owner_entry, :followed_entry, :companion_tag, :reply, :like, :registration] do
        notification_fixture(%{
          recipient_uri: sub.uri,
          type: type,
          subject_uri: "https://example.com/s/#{type}",
          summary: "a #{type} happened"
        })
      end

      assert %{sent: 1} = Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        for type <- [:owner_entry, :followed_entry, :companion_tag, :reply, :like, :registration] do
          assert email.text_body =~ "a #{type} happened"
        end
      end)
    end

    test "skips a subscriber with no pending rows", %{sub: sub} do
      summary = Notifications.Digests.deliver(:daily, DateTime.utc_now())
      assert summary == %{sent: 0, skipped: 1}
      assert rows_for(sub.uri) == []
      assert_no_email_sent()
    end

    test "a subject with rows of two types appears once, keeping the higher-priority line",
         %{sub: sub} do
      subject = "https://example.com/entries/shared-#{System.unique_integer([:positive])}"

      kept =
        notification_fixture(%{
          recipient_uri: sub.uri,
          type: :owner_entry,
          subject_uri: subject,
          summary: "Bob published a post: Rome"
        })

      collapsed =
        notification_fixture(%{
          recipient_uri: sub.uri,
          type: :followed_entry,
          subject_uri: subject,
          summary: "Bob posted a post: Rome"
        })

      assert %{sent: 1} = Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert_email_sent(fn email ->
        # higher-priority (owner_entry) line kept, lower-priority one dropped
        assert email.text_body =~ "Bob published a post: Rome"
        refute email.text_body =~ "Bob posted a post: Rome"
        # the subject's summary text occurs exactly once in each body
        assert body_count(email.text_body, "Rome") == 1
        assert body_count(email.html_body, "Rome") == 1
      end)

      # both rows are stamped so neither resurfaces next run
      assert Repo.get!(Notification, kept.id).sent_at != nil
      assert Repo.get!(Notification, collapsed.id).sent_at != nil
    end

    test "excludes rows newer than the send offset", %{sub: sub} do
      put_send_offset(30)

      old = notification_fixture(%{recipient_uri: sub.uri, summary: "old"})
      backdate_notification(old, 60)
      fresh = notification_fixture(%{recipient_uri: sub.uri, summary: "fresh"})

      Notifications.Digests.deliver(:daily, DateTime.utc_now())

      assert Repo.get!(Notification, old.id).sent_at != nil
      assert Repo.get!(Notification, fresh.id).sent_at == nil
    end

    test "does not include a subscriber on a different cadence" do
      weekly = subscriber_fixture(:weekly)
      notification_fixture(%{recipient_uri: weekly.uri})
      flush_emails()

      summary = Notifications.Digests.deliver(:daily, DateTime.utc_now())
      assert summary.sent == 0
      assert_no_email_sent()
    end

    test "does not email an unconfirmed person with pending rows" do
      {:ok, unconfirmed} = Notifications.set_schedule(unconfirmed_person_fixture(), :daily)
      n = notification_fixture(%{recipient_uri: unconfirmed.uri})
      flush_emails()

      assert %{sent: 0} = Notifications.Digests.deliver(:daily, DateTime.utc_now())
      assert Repo.get!(Notification, n.id).sent_at == nil
      assert_no_email_sent()
    end

    test "does not resend already-sent rows", %{sub: sub} do
      n = notification_fixture(%{recipient_uri: sub.uri})

      Repo.update_all(from(x in Notification, where: x.id == ^n.id),
        set: [sent_at: DateTime.utc_now(:second)]
      )

      summary = Notifications.Digests.deliver(:daily, DateTime.utc_now())
      assert summary == %{sent: 0, skipped: 1}
      assert_no_email_sent()
    end

    test "leaves rows unsent when delivery fails", %{sub: sub} do
      n = notification_fixture(%{recipient_uri: sub.uri})

      summary =
        discard_log(fn ->
          Notifications.Digests.deliver(:daily, DateTime.utc_now(), mailer: __MODULE__.FailMailer)
        end)

      assert summary == %{sent: 0, skipped: 1}
      assert Repo.get!(Notification, n.id).sent_at == nil
    end

    test "logs a warning identifying the recipient and deferred count on delivery failure",
         %{sub: sub} do
      notification_fixture(%{recipient_uri: sub.uri})
      notification_fixture(%{recipient_uri: sub.uri})

      log =
        capture_log(fn ->
          Notifications.Digests.deliver(:daily, DateTime.utc_now(), mailer: __MODULE__.FailMailer)
        end)

      assert log =~ "notification digest delivery failed"
      assert log =~ "recipient=#{sub.uri}"
      assert log =~ "deferred=2"
    end

    test "one subscriber whose send raises does not abort the batch", %{sub: sub_ok} do
      sub_bad = subscriber_fixture(:daily)
      n_ok = notification_fixture(%{recipient_uri: sub_ok.uri, summary: "ok row"})
      n_bad = notification_fixture(%{recipient_uri: sub_bad.uri, summary: "bad row"})
      flush_emails()

      Process.put(:raise_digest_for, sub_bad.email)

      summary =
        discard_log(fn ->
          Notifications.Digests.deliver(:daily, DateTime.utc_now(),
            mailer: __MODULE__.SelectiveRaiseMailer
          )
        end)

      assert summary == %{sent: 1, skipped: 1}
      # the healthy subscriber's rows were still delivered and stamped
      assert Repo.get!(Notification, n_ok.id).sent_at != nil
      # the crashing subscriber's rows stay unsent for the next run
      assert Repo.get!(Notification, n_bad.id).sent_at == nil
    end
  end

  describe "Digests.purge_sent_older_than_hours/1" do
    test "deletes only rows sent before the cutoff" do
      sub = subscriber_fixture(:daily)
      old = notification_fixture(%{recipient_uri: sub.uri})
      recent = notification_fixture(%{recipient_uri: sub.uri})
      pending = notification_fixture(%{recipient_uri: sub.uri})

      long_ago = DateTime.add(DateTime.utc_now(), -200 * 3600, :second)
      Repo.update_all(from(n in Notification, where: n.id == ^old.id), set: [sent_at: long_ago])

      Repo.update_all(from(n in Notification, where: n.id == ^recent.id),
        set: [sent_at: DateTime.utc_now(:second)]
      )

      assert {:ok, 1} = Notifications.Digests.purge_sent_older_than_hours(168)
      refute Repo.get(Notification, old.id)
      assert Repo.get(Notification, recent.id)
      assert Repo.get(Notification, pending.id)
    end
  end

  ## Helpers

  defp insert_follow(follower_uri, following_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    Repo.insert!(%Follow{
      id: id,
      uri: "https://example.com/follows/#{id}",
      follower_uri: follower_uri,
      following_uri: following_uri,
      origin: :remote,
      accepted_at: DateTime.utc_now(:second)
    })
  end

  defp insert_note(attrs) do
    id = Revix.Ecto.Base58Id.autogenerate()

    defaults = %{
      id: id,
      uri: "https://example.com/notes/#{id}",
      url: "https://example.com/notes/#{id}",
      type: :note,
      origin: :local,
      content: "a note",
      published_at_utc: DateTime.utc_now(:second),
      published_at_local: NaiveDateTime.utc_now(:second),
      published_tz: "UTC"
    }

    {:ok, note} =
      %Entry{} |> Ecto.Changeset.change(Map.merge(defaults, attrs)) |> Repo.insert()

    note
  end

  defp note_for(%Entry{} = parent, author_uri) do
    id = Revix.Ecto.Base58Id.autogenerate()

    Repo.insert!(%Entry{
      id: id,
      uri: "https://example.com/notes/#{id}",
      url: "https://example.com/notes/#{id}",
      type: :note,
      origin: :local,
      author_uri: author_uri,
      in_reply_to_uri: parent.uri,
      context: parent.context,
      content: "a comment",
      published_at_utc: DateTime.utc_now(:second),
      published_at_local: NaiveDateTime.utc_now(:second),
      published_tz: "Etc/UTC"
    })
  end

  defp only(rows, type), do: Enum.filter(rows, &(&1.type == type))

  defp companion_row(entry_uri, person_uri) do
    %Revix.EntryPeople.EntryPerson{
      id: Revix.Ecto.Base58Id.autogenerate(),
      entry_uri: entry_uri,
      person_uri: person_uri,
      type: :companion,
      origin: :local
    }
  end

  defmodule FailMailer do
    def deliver(_email), do: {:error, :smtp_down}
  end

  # Raises for the address stashed in the caller's process dict, delivers otherwise.
  defmodule SelectiveRaiseMailer do
    def deliver(email) do
      {_, to} = List.first(email.to)

      if to == Process.get(:raise_digest_for) do
        raise "boom for #{to}"
      else
        {:ok, %{}}
      end
    end
  end

  defp flush_emails do
    receive do
      {:email, _} -> flush_emails()
    after
      0 -> :ok
    end
  end

  defp digest_row(sub, type, subject_uri, summary, inserted_at) do
    notification_fixture(%{
      recipient_uri: sub.uri,
      type: type,
      subject_uri: subject_uri,
      summary: summary,
      inserted_at: inserted_at
    })
  end

  # True when every summary appears in `body`, in the given order.
  defp summaries_in_order(body, summaries) do
    positions = Enum.map(summaries, fn s -> :binary.match(body, s) end)
    Enum.all?(positions, &(&1 != :nomatch)) and positions == Enum.sort(positions)
  end

  defp body_count(body, needle) do
    body |> String.split(needle) |> length() |> Kernel.-(1)
  end

  # Runs `fun`, swallowing its log output, and returns `fun`'s result.
  defp discard_log(fun) do
    {result, _log} = ExUnit.CaptureLog.with_log(fun)
    result
  end

  # Overrides only :send_offset_minutes in the :notifications config for this test.
  defp put_send_offset(minutes) do
    original = Application.get_env(:revix, :notifications)

    Application.put_env(
      :revix,
      :notifications,
      Keyword.put(original, :send_offset_minutes, minutes)
    )

    on_exit(fn -> Application.put_env(:revix, :notifications, original) end)
  end
end
