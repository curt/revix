defmodule Revix.Workers.ProcessInboundUpdateNoteWorkerTest do
  use Revix.DataCase, async: false

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.EntryPlaces
  alias Revix.Follows
  alias Revix.Media
  alias Revix.Places
  alias Revix.Workers.ProcessInboundUpdateNoteWorker

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.FederationFixtures

  @jpeg_binary File.read!("test/support/fixtures/test.jpg")

  @actor_uri "https://remote.example.com/users/alice"
  @note_uri "https://remote.example.com/users/alice/notes/abc123"

  defp base_note(opts \\ []) do
    %{
      "id" => @note_uri,
      "type" => "Note",
      "content" => Keyword.get(opts, :content, "<p>Original</p>"),
      "inReplyTo" => Keyword.get(opts, :in_reply_to),
      "context" => Keyword.get(opts, :context),
      "published" => "2026-05-14T10:00:00Z"
    }
  end

  defp base_activity(note) do
    %{
      "type" => "Update",
      "id" => "#{@actor_uri}/activities/1",
      "actor" => @actor_uri,
      "object" => note
    }
  end

  defp perform(activity, person_id) do
    perform_job(ProcessInboundUpdateNoteWorker, %{
      "activity" => activity,
      "person_id" => person_id
    })
  end

  describe "perform/1" do
    test "replaces the note's tags with the ones it now has" do
      person = person_fixture()
      stub_actor(@actor_uri)
      {:ok, _} = Follows.follow(person_scope_fixture(person), @actor_uri)

      note =
        []
        |> base_note()
        |> Map.put("tag", [
          %{
            "type" => "Hashtag",
            "name" => "#Hiking",
            "href" => "https://remote.example.com/tags/hiking"
          }
        ])

      assert :ok = perform(base_activity(note), person.id)

      note =
        Map.put(note, "tag", [
          %{
            "type" => "Hashtag",
            "name" => "#Biking",
            "href" => "https://remote.example.com/tags/biking"
          }
        ])

      assert :ok = perform(base_activity(note), person.id)

      entry = Repo.get_by!(Entry, uri: @note_uri)
      assert [%Revix.Tags.Tag{name: "Biking"}] = Revix.Tags.list_tags_for_entry(entry)
      refute Repo.get_by(Revix.Tags.Tag, author_uri: @actor_uri, slug: "hiking")
    end

    test "updates an existing remote entry when context is a local entry" do
      person = person_fixture()
      checkin = checkin_fixture()

      {:ok, existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      Entries.subscribe_to_context(checkin.context)

      note = base_note(content: "<p>Updated!</p>", in_reply_to: checkin.uri, context: checkin.uri)
      activity = base_activity(note)

      assert :ok = perform(activity, person.id)

      updated = Repo.get!(Entry, existing.id)
      assert updated.content_html == "<p>Updated!</p>"

      assert_received {:note_updated, _}
    end

    test "creates entry when not found (upsert path)" do
      person = person_fixture()
      checkin = checkin_fixture()

      note = base_note(in_reply_to: checkin.uri, context: checkin.uri)
      activity = base_activity(note)

      assert :ok = perform(activity, person.id)
      assert Repo.get_by!(Entry, uri: @note_uri).origin == :remote
    end

    test "upsert path stores one located note with a startTime as a checkin" do
      checkin = checkin_fixture()

      note =
        [in_reply_to: checkin.uri, context: checkin.uri]
        |> base_note()
        |> Map.put("location", %{
          "type" => "Place",
          "id" => "https://remote.example.com/places/up-1",
          "name" => "Remote Cafe",
          "latitude" => 40.0,
          "longitude" => -105.0
        })
        |> Map.put("startTime", "2026-05-14T18:00:00Z")

      assert :ok = perform(base_activity(note), person_fixture().id)

      saved = Repo.get_by!(Entry, uri: @note_uri)
      assert saved.type == :checkin
      assert saved.starts_at_utc == ~U[2026-05-14 18:00:00Z]
    end

    test "normalizes a local display URL in inReplyTo before storing" do
      local_host = Application.get_env(:revix, RevixWeb.Endpoint)[:url][:host]
      id = Revix.Ecto.Base58Id.autogenerate()
      checkin_uri = "http://#{local_host}/checkins/#{id}"
      checkin_fixture(%{id: id, uri: checkin_uri, url: checkin_uri, context: checkin_uri})

      note = base_note(in_reply_to: checkin_uri <> "/some-place-slug")

      assert :ok = perform(base_activity(note), person_fixture().id)
      assert Repo.get_by!(Entry, uri: @note_uri).in_reply_to_uri == checkin_uri
    end

    test "upsert path marks a reply that only a fetched entry anchors" do
      parent =
        %{origin: :remote}
        |> checkin_fixture()
        |> Ecto.Changeset.change(fetched_at: ~U[2026-12-01 12:00:00Z])
        |> Repo.update!()

      note = base_note(in_reply_to: parent.uri, context: parent.uri)

      assert :ok = perform(base_activity(note), person_fixture().id)
      assert %DateTime{} = Repo.get_by!(Entry, uri: @note_uri).fetched_at
    end

    test "upsert path rejects a note whose id is on a different server than its actor" do
      person = person_fixture()
      checkin = checkin_fixture()
      squatted = "https://victim.example/notes/1"

      note =
        [in_reply_to: checkin.uri, context: checkin.uri]
        |> base_note()
        |> Map.put("id", squatted)

      assert {:error, _} = perform(base_activity(note), person.id)
      assert Repo.get_by(Entry, uri: squatted) == nil
    end

    test "upsert broadcasts :note_created when entry did not exist" do
      person = person_fixture()
      checkin = checkin_fixture()

      Entries.subscribe_to_context(checkin.context)

      note = base_note(in_reply_to: checkin.uri, context: checkin.uri)
      activity = base_activity(note)

      assert :ok = perform(activity, person.id)
      assert_received {:note_created, _}
    end

    test "persists when actor is followed by a local user (no local context)" do
      follower = person_fixture()
      scope = person_scope_fixture(follower)
      stub_actor(@actor_uri)
      {:ok, _} = Follows.follow(scope, @actor_uri)

      note = base_note()
      activity = base_activity(note)

      assert :ok = perform(activity, follower.id)
      assert Repo.get_by!(Entry, uri: @note_uri).origin == :remote
    end

    test "creates entry when inReplyTo resolves to a remote-origin entry (reply to a remote reply, GH #39)" do
      person = person_fixture()
      remote_note = checkin_fixture(%{origin: :remote, type: :note})

      note = base_note(in_reply_to: remote_note.uri)
      activity = base_activity(note)

      assert :ok = perform(activity, person.id)

      saved = Repo.get_by!(Entry, uri: @note_uri)
      assert saved.origin == :remote
      assert saved.in_reply_to_uri == remote_note.uri
      assert saved.context == remote_note.context
    end

    test "silently ignores if no local context and actor not followed by any local user" do
      person = person_fixture()

      note =
        base_note(
          in_reply_to: "https://remote.example.com/foreign",
          context: "https://remote.example.com/foreign"
        )

      activity = base_activity(note)

      assert :ok = perform(activity, person.id)
      assert is_nil(Repo.get_by(Entry, uri: @note_uri))
    end

    test "silently ignores update when actor does not own the existing entry" do
      person = person_fixture()
      checkin = checkin_fixture()
      mallory_uri = "https://remote.example.com/users/mallory"

      {:ok, existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      note = base_note(content: "<p>Hijacked</p>", in_reply_to: checkin.uri, context: checkin.uri)

      activity = %{
        "type" => "Update",
        "id" => "#{mallory_uri}/activities/1",
        "actor" => mallory_uri,
        "object" => note
      }

      assert :ok = perform(activity, person.id)

      unchanged = Repo.get!(Entry, existing.id)
      assert unchanged.content_html == "<p>Original</p>"
      assert unchanged.author_uri == @actor_uri
    end

    test "silently ignores update to a local-origin entry" do
      person = person_fixture()
      checkin = checkin_fixture()

      # Use the checkin's URI as the note URI — it's local-origin
      note = %{
        base_note()
        | "id" => checkin.uri,
          "inReplyTo" => checkin.uri,
          "context" => checkin.uri
      }

      activity = base_activity(note)

      assert :ok = perform(activity, person.id)

      # The checkin must still exist and be unchanged
      assert Repo.get_by!(Entry, uri: checkin.uri).origin == :local
    end

    test "returns error when object is not a map" do
      person = person_fixture()

      activity = %{
        "type" => "Update",
        "id" => "#{@actor_uri}/activities/1",
        "actor" => @actor_uri,
        "object" => @note_uri
      }

      assert {:error, :invalid_activity} = perform(activity, person.id)
    end

    test "returns error when object has no id" do
      person = person_fixture()

      activity = %{
        "type" => "Update",
        "id" => "#{@actor_uri}/activities/1",
        "actor" => @actor_uri,
        "object" => %{"type" => "Note", "content" => "x"}
      }

      assert {:error, :invalid_activity} = perform(activity, person.id)
    end
  end

  describe "attachment import on update" do
    test "does not download an attachment from a private address on update" do
      person = person_fixture()
      checkin = checkin_fixture()

      {:ok, _existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      Req.Test.stub(:inbound_attachment, fn _conn -> flunk("request should not be sent") end)

      note =
        base_note(in_reply_to: checkin.uri, context: checkin.uri)
        |> Map.put("attachment", %{
          "type" => "Document",
          "mediaType" => "image/jpeg",
          "url" => "https://internal.example/update.jpg"
        })

      assert :ok = perform(base_activity(note), person.id)

      entry = Repo.get_by!(Entry, uri: @note_uri)
      assert Media.get_images_for_entry(entry.id) == []
    end

    test "downloads and attaches a Document attachment when updating" do
      person = person_fixture()
      checkin = checkin_fixture()

      {:ok, _existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      Req.Test.stub(:inbound_attachment, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("content-type", "image/jpeg")
        |> Plug.Conn.send_resp(200, @jpeg_binary)
      end)

      note =
        base_note(in_reply_to: checkin.uri, context: checkin.uri)
        |> Map.put("attachment", %{
          "type" => "Document",
          "mediaType" => "image/jpeg",
          "url" => "https://remote.example.com/media/update.jpg"
        })

      assert :ok = perform(base_activity(note), person.id)

      entry = Repo.get_by!(Entry, uri: @note_uri)
      assert length(Media.get_images_for_entry(entry.id)) == 1
    end

    test "downloads attachments on update without asking for a compressed response" do
      person = person_fixture()
      checkin = checkin_fixture()
      test_pid = self()

      {:ok, _existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      Req.Test.stub(:inbound_attachment, fn conn ->
        send(test_pid, {:accept_encoding, Plug.Conn.get_req_header(conn, "accept-encoding")})

        conn
        |> Plug.Conn.put_resp_header("content-type", "image/jpeg")
        |> Plug.Conn.send_resp(200, @jpeg_binary)
      end)

      note =
        base_note(in_reply_to: checkin.uri, context: checkin.uri)
        |> Map.put("attachment", %{
          "type" => "Document",
          "mediaType" => "image/jpeg",
          "url" => "https://remote.example.com/media/update.jpg"
        })

      assert :ok = perform(base_activity(note), person.id)
      assert_received {:accept_encoding, []}
    end

    test "silently skips attachment with bad magic bytes on update" do
      person = person_fixture()
      checkin = checkin_fixture()

      {:ok, _existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      Req.Test.stub(:inbound_attachment, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("content-type", "image/jpeg")
        |> Plug.Conn.send_resp(200, "not an image")
      end)

      note =
        base_note(in_reply_to: checkin.uri, context: checkin.uri)
        |> Map.put("attachment", %{
          "type" => "Document",
          "mediaType" => "image/jpeg",
          "url" => "https://remote.example.com/media/bad.jpg"
        })

      assert :ok = perform(base_activity(note), person.id)

      entry = Repo.get_by!(Entry, uri: @note_uri)
      assert [] = Media.get_images_for_entry(entry.id)
    end
  end

  describe "location import on update" do
    test "links places via EntryPlaces when entry has multiple locations" do
      person = person_fixture()
      checkin = checkin_fixture()

      {:ok, _existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      note =
        base_note(in_reply_to: checkin.uri, context: checkin.uri)
        |> Map.put("location", [
          %{
            "type" => "Place",
            "id" => "https://remote.example.com/places/u1",
            "name" => "Update Place A",
            "latitude" => 40.0,
            "longitude" => -105.0
          },
          %{
            "type" => "Place",
            "id" => "https://remote.example.com/places/u2",
            "name" => "Update Place B",
            "latitude" => 41.0,
            "longitude" => -106.0
          }
        ])

      assert :ok = perform(base_activity(note), person.id)

      entry = Repo.get_by!(Entry, uri: @note_uri)
      assert length(EntryPlaces.get_places_for_entry(entry.uri)) == 2
    end

    test "upserts the remote Place record on update" do
      person = person_fixture()
      checkin = checkin_fixture()

      {:ok, _existing} =
        Entries.Inbound.create_inbound_note(%{
          uri: @note_uri,
          url: @note_uri,
          author_uri: @actor_uri,
          content_html: "<p>Original</p>",
          in_reply_to_uri: checkin.uri,
          context: checkin.uri,
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      note =
        base_note(in_reply_to: checkin.uri, context: checkin.uri)
        |> Map.put("location", %{
          "type" => "Place",
          "id" => "https://remote.example.com/places/u3",
          "name" => "Upserted Place",
          "latitude" => 42.0,
          "longitude" => -107.0
        })

      assert :ok = perform(base_activity(note), person.id)

      assert {:ok, place} =
               Places.upsert_remote_place(%{
                 uri: "https://remote.example.com/places/u3",
                 name: "Upserted Place",
                 latitude: 42.0,
                 longitude: -107.0
               })

      assert place.origin == :remote
    end
  end
end
