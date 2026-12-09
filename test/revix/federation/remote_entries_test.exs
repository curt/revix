defmodule Revix.Federation.RemoteEntriesTest do
  use Revix.DataCase, async: false

  alias Revix.Entries.Entry
  alias Revix.Federation.RemoteEntries
  alias Revix.FederationFixtures
  alias Revix.People.Person
  alias Revix.Repo

  import Ecto.Query
  import Revix.EntriesFixtures

  @actor_uri "https://remote.example.com/users/alice"
  @note_uri "https://remote.example.com/users/alice/statuses/1"
  @public "https://www.w3.org/ns/activitystreams#Public"
  @now ~U[2026-12-06 12:00:00Z]

  defp note(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => @note_uri,
        "type" => "Note",
        "attributedTo" => @actor_uri,
        "content" => "<p>Hello</p>",
        "published" => "2026-12-01T10:00:00Z",
        "to" => [@public],
        "cc" => ["#{@actor_uri}/followers"]
      },
      overrides
    )
  end

  # Serves the actor and, at every other path, `object`.
  defp stub_remote(object) do
    Req.Test.stub(:federation, fn conn ->
      case conn.request_path do
        "/users/alice" -> Req.Test.json(conn, FederationFixtures.remote_actor_map())
        "/users/alice/avatar.png" -> Plug.Conn.send_resp(conn, 404, "")
        _ -> Req.Test.json(conn, object)
      end
    end)
  end

  defp fetch(input), do: RemoteEntries.fetch_entry(input, now: @now)

  defp fetched_parent(fetched_at) do
    %{origin: :remote}
    |> checkin_fixture()
    |> Ecto.Changeset.change(fetched_at: fetched_at)
    |> Repo.update!()
  end

  describe "fetch_entry/2" do
    test "stores a public note with its author and marks it fetched" do
      stub_remote(note())

      assert {:ok, %Entry{uri: @note_uri, type: :note, origin: :remote, fetched_at: @now}} =
               fetch(@note_uri)

      assert %Person{origin: :remote} = Repo.get_by!(Person, uri: @actor_uri)
    end

    test "announces the note to its conversation but not to the home feed" do
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")
      Phoenix.PubSub.subscribe(Revix.PubSub, "context:https://remote.example.com/contexts/1")
      stub_remote(note(%{"context" => "https://remote.example.com/contexts/1"}))

      assert {:ok, %Entry{id: id}} = fetch(@note_uri)
      assert_received {:note_created, %Entry{id: ^id}}
      refute_received {:note_created, _}
    end

    test "queues an import of the note's likes" do
      likes = "#{@note_uri}/likes"
      stub_remote(note(%{"likes" => likes}))

      assert {:ok, _entry} = fetch(@note_uri)

      assert_enqueued(
        worker: Revix.Workers.ImportRemoteLikesWorker,
        args: %{"entry_uri" => @note_uri, "likes" => likes}
      )
    end

    test "queues no likes import for a note without a likes collection" do
      stub_remote(note())

      assert {:ok, _entry} = fetch(@note_uri)
      refute_enqueued(worker: Revix.Workers.ImportRemoteLikesWorker)
    end

    test "queues an import of the likes when refetching" do
      stub_remote(note())
      {:ok, _entry} = fetch(@note_uri)
      likes = %{"type" => "Collection", "totalItems" => 2}
      stub_remote(note(%{"likes" => likes}))

      assert {:updated, _entry} = fetch(@note_uri)

      assert_enqueued(
        worker: Revix.Workers.ImportRemoteLikesWorker,
        args: %{"entry_uri" => @note_uri, "likes" => likes}
      )
    end

    test "queues no likes import when the refetch fails" do
      stub_remote(note())
      {:ok, _entry} = fetch(@note_uri)
      stub_remote(note(%{"likes" => "#{@note_uri}/likes", "to" => [], "cc" => []}))

      assert {:stale, _entry, :not_public} = fetch(@note_uri)
      refute_enqueued(worker: Revix.Workers.ImportRemoteLikesWorker)
    end

    test "trims surrounding whitespace" do
      stub_remote(note())
      assert {:ok, %Entry{uri: @note_uri}} = fetch("  #{@note_uri}\n")
    end

    test "follows a permalink to the object's own id" do
      stub_remote(note())
      assert {:ok, %Entry{uri: @note_uri}} = fetch("https://remote.example.com/@alice/1")
    end

    test "stores one location and a start time as a checkin" do
      loc = %{
        "type" => "Place",
        "id" => "https://remote.example.com/places/p1",
        "name" => "Cafe",
        "latitude" => 40.0,
        "longitude" => -105.0
      }

      stub_remote(note(%{"location" => loc, "startTime" => "2026-12-01T09:00:00Z"}))

      assert {:ok, %Entry{type: :checkin, place_uri: "https://remote.example.com/places/p1"}} =
               fetch(@note_uri)
    end

    test "accepts an author given as an object or a list" do
      stub_remote(note(%{"attributedTo" => [%{"type" => "Person", "id" => @actor_uri}]}))
      assert {:ok, %Entry{author_uri: @actor_uri}} = fetch(@note_uri)
    end

    test "accepts public addressing in cc and in compact form" do
      stub_remote(note(%{"to" => [], "cc" => "as:Public"}))
      assert {:ok, %Entry{}} = fetch(@note_uri)
    end

    test "returns a local entry without fetching" do
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)
      checkin = checkin_fixture()

      assert {:existing, %Entry{id: id}} = fetch(checkin.uri)
      assert id == checkin.id
    end

    test "refetches a stored remote entry and updates it in place" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      stub_remote(note(%{"content" => "<p>Edited</p>"}))

      assert {:updated, %Entry{id: ^id, content_html: "<p>Edited</p>", fetched_at: @now}} =
               RemoteEntries.fetch_entry(@note_uri, now: ~U[2026-12-07 12:00:00Z])

      assert Repo.get!(Entry, id).content_html == "<p>Edited</p>"
    end

    test "refetches a stored remote entry reached through a permalink" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      stub_remote(note(%{"content" => "<p>Edited</p>"}))

      assert {:updated, %Entry{id: ^id, content_html: "<p>Edited</p>", fetched_at: @now}} =
               RemoteEntries.fetch_entry("https://remote.example.com/@alice/1",
                 now: ~U[2026-12-07 12:00:00Z]
               )
    end

    test "leaves a delivered entry unmarked when refetching it" do
      checkin = checkin_fixture()
      stub_remote(note(%{"inReplyTo" => checkin.uri}))
      {:ok, %Entry{id: id, fetched_at: nil}} = fetch(@note_uri)
      parent = fetched_parent(nil)
      stub_remote(note(%{"inReplyTo" => parent.uri, "content" => "<p>Moved</p>"}))

      assert {:updated, %Entry{id: ^id, fetched_at: nil, content_html: "<p>Moved</p>"}} =
               fetch(@note_uri)
    end

    test "keeps the stored copy when a permalink's refetch fails" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      stub_remote(note(%{"to" => [], "cc" => []}))

      assert {:stale, %Entry{id: ^id}, :not_public} =
               fetch("https://remote.example.com/@alice/1")
    end

    test "maps a refetched reply's local parent URL to the parent's URI" do
      id = Revix.Ecto.Base58Id.autogenerate()
      uri = "http://localhost/checkins/#{id}"
      checkin = checkin_fixture(%{id: id, uri: uri, url: uri})
      stub_remote(note())
      {:ok, %Entry{id: note_id}} = fetch(@note_uri)
      stub_remote(note(%{"inReplyTo" => uri <> "/some-place"}))

      assert {:updated, %Entry{id: ^note_id, in_reply_to_uri: in_reply_to}} = fetch(@note_uri)
      assert in_reply_to == checkin.uri
    end

    test "re-imports as a fetched entry one purged during its refetch" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      Repo.delete_all(from p in Person, where: p.uri == @actor_uri)
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")

      Req.Test.stub(:federation, fn conn ->
        case conn.request_path do
          "/users/alice" ->
            Repo.delete_all(from e in Entry, where: e.id == ^id)
            Req.Test.json(conn, FederationFixtures.remote_actor_map())

          "/users/alice/avatar.png" ->
            Plug.Conn.send_resp(conn, 404, "")

          _ ->
            Req.Test.json(conn, note())
        end
      end)

      assert {:updated, %Entry{fetched_at: fetched_at}} =
               RemoteEntries.fetch_entry(@note_uri, now: ~U[2026-12-08 12:00:00Z])

      assert fetched_at == ~U[2026-12-08 12:00:00Z]
      refute_received {:note_created, _}
    end

    test "keeps the stored copy when the original is gone" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      Req.Test.stub(:federation, fn conn -> Plug.Conn.send_resp(conn, 410, "") end)

      assert {:stale, %Entry{id: ^id}, {:http_error, 410}} = fetch(@note_uri)
      assert Repo.get!(Entry, id).content_html == "<p>Hello</p>"
    end

    test "keeps the stored copy when the original is no longer public" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      stub_remote(note(%{"to" => [], "cc" => [], "content" => "<p>Private</p>"}))

      assert {:stale, %Entry{id: ^id}, :not_public} = fetch(@note_uri)
      assert Repo.get!(Entry, id).content_html == "<p>Hello</p>"
    end

    test "keeps the stored copy when the original names another author" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      mallory = "https://remote.example.com/users/mallory"

      Req.Test.stub(:federation, fn conn ->
        case conn.request_path do
          "/users/mallory" -> Req.Test.json(conn, FederationFixtures.remote_actor_map(mallory))
          "/users/mallory/avatar.png" -> Plug.Conn.send_resp(conn, 404, "")
          _ -> Req.Test.json(conn, note(%{"attributedTo" => mallory, "content" => "<p>X</p>"}))
        end
      end)

      assert {:stale, %Entry{id: ^id}, :not_owner} = fetch(@note_uri)
      assert %Entry{author_uri: @actor_uri, content_html: "<p>Hello</p>"} = Repo.get!(Entry, id)
    end

    test "keeps the stored copy when its author is now blocked" do
      stub_remote(note())
      {:ok, %Entry{id: id}} = fetch(@note_uri)
      {:ok, _} = Revix.Blocks.create_block(%{kind: :user, value: @actor_uri})
      stub_remote(note(%{"content" => "<p>Edited</p>"}))

      assert {:stale, %Entry{id: ^id}, :blocked} = fetch(@note_uri)
      assert Repo.get!(Entry, id).content_html == "<p>Hello</p>"
    end

    test "leaves a reply to a known entry unmarked, as if delivered" do
      checkin = checkin_fixture()
      stub_remote(note(%{"inReplyTo" => checkin.uri}))

      assert {:ok, %Entry{fetched_at: nil, in_reply_to_uri: in_reply_to}} = fetch(@note_uri)
      assert in_reply_to == checkin.uri
    end

    test "marks a reply to another fetched entry, which can't keep it" do
      parent = fetched_parent(~U[2026-12-01 12:00:00Z])
      stub_remote(note(%{"inReplyTo" => parent.uri, "context" => parent.uri}))

      assert {:ok, %Entry{fetched_at: @now}} = fetch(@note_uri)
    end

    test "leaves a reply to a delivered remote entry unmarked" do
      parent = fetched_parent(nil)
      stub_remote(note(%{"inReplyTo" => parent.uri}))

      assert {:ok, %Entry{fetched_at: nil}} = fetch(@note_uri)
    end

    test "does not fetch an unknown URL on this site" do
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)
      host = Revix.URLs.local_host()

      assert fetch("https://#{host}/notes/nope") == {:error, :not_found}
    end

    test "refuses an object whose id is on this site" do
      stub_remote(note(%{"id" => "https://#{Revix.URLs.local_host()}/notes/x"}))
      assert fetch(@note_uri) == {:error, :not_found}
    end

    test "rejects input that is not a URL" do
      assert fetch("not a url") == {:error, :invalid_url}
      assert fetch("ftp://remote.example.com/x") == {:error, :invalid_url}
      assert fetch("") == {:error, :invalid_url}
      assert RemoteEntries.fetch_entry(nil) == {:error, :invalid_url}
    end

    test "refuses plain http" do
      assert fetch("http://remote.example.com/notes/1") == {:error, :unsafe_url}
    end

    test "refuses a blocked URL before fetching" do
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)
      {:ok, _} = Revix.Blocks.create_block(%{kind: :domain, value: "remote.example.com"})

      assert fetch(@note_uri) == {:error, :blocked}
    end

    test "refuses an object whose id is on a blocked host" do
      {:ok, _} = Revix.Blocks.create_block(%{kind: :domain, value: "blocked.example"})

      Req.Test.stub(:federation, fn conn ->
        Req.Test.json(conn, note(%{"id" => "https://blocked.example/notes/1"}))
      end)

      assert fetch("https://elsewhere.example/n/1") == {:error, :blocked}
    end

    test "refuses a blocked author" do
      {:ok, _} = Revix.Blocks.create_block(%{kind: :user, value: @actor_uri})
      stub_remote(note())

      assert fetch(@note_uri) == {:error, :blocked}
      refute Repo.get_by(Entry, uri: @note_uri)
    end

    test "refuses an object that is not public" do
      stub_remote(note(%{"to" => ["#{@actor_uri}/followers"], "cc" => []}))

      assert fetch(@note_uri) == {:error, :not_public}
      refute Repo.get_by(Entry, uri: @note_uri)
      refute Repo.get_by(Person, uri: @actor_uri)
    end

    test "refuses an actor or other non-entry object" do
      stub_remote(FederationFixtures.remote_actor_map(@note_uri))
      assert fetch(@note_uri) == {:error, :unsupported_type}
    end

    test "refuses an object with no author" do
      stub_remote(Map.delete(note(), "attributedTo"))
      assert fetch(@note_uri) == {:error, :no_author}
    end

    test "refuses a note whose author is on another server" do
      Req.Test.stub(:federation, fn conn ->
        case conn.host do
          "other.example" ->
            Req.Test.json(
              conn,
              FederationFixtures.remote_actor_map("https://other.example/u/bob")
            )

          _ ->
            Req.Test.json(conn, note(%{"attributedTo" => "https://other.example/u/bob"}))
        end
      end)

      assert {:error, %Ecto.Changeset{}} = fetch(@note_uri)
    end

    test "passes fetch errors through" do
      Req.Test.stub(:federation, fn conn -> Plug.Conn.send_resp(conn, 410, "") end)
      assert fetch(@note_uri) == {:error, {:http_error, 410}}
    end

    test "passes author fetch errors through" do
      Req.Test.stub(:federation, fn conn ->
        case conn.request_path do
          "/users/alice" -> Plug.Conn.send_resp(conn, 401, "")
          _ -> Req.Test.json(conn, note())
        end
      end)

      assert fetch(@note_uri) == {:error, {:http_error, 401}}
    end
  end
end
