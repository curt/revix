defmodule Revix.Workers.ImportRemoteLikesWorkerTest do
  use Revix.DataCase, async: false

  alias Revix.Entries
  alias Revix.FederationFixtures
  alias Revix.Likes
  alias Revix.Workers.ImportRemoteLikesWorker

  @note_uri "https://remote.example.com/notes/1"
  @likes_url "https://remote.example.com/notes/1/likes"
  @bob "https://remote.example.com/users/bob"
  @context "https://remote.example.com/contexts/1"

  setup do
    {:ok, note} =
      Entries.Inbound.create_inbound_note(%{
        uri: @note_uri,
        url: @note_uri,
        author_uri: "https://remote.example.com/users/alice",
        content_html: "<p>Hi</p>",
        context: @context,
        published_at_utc: ~U[2026-12-01 10:00:00Z]
      })

    %{note: note}
  end

  defp stub_likes(collection) do
    Req.Test.stub(:federation, fn conn ->
      case conn.request_path do
        "/users/bob" -> Req.Test.json(conn, FederationFixtures.remote_actor_map(@bob))
        "/notes/1/likes" -> respond(conn, collection)
        "/likes/1" -> Req.Test.json(conn, bob_like())
        _ -> Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp respond(conn, status) when is_integer(status), do: Plug.Conn.send_resp(conn, status, "")
  defp respond(conn, doc), do: Req.Test.json(conn, doc)

  defp bob_like do
    %{
      "id" => "https://remote.example.com/likes/1",
      "type" => "Like",
      "actor" => @bob,
      "object" => @note_uri
    }
  end

  test "stores the entry's likes and tells its conversation" do
    stub_likes(%{
      "id" => @likes_url,
      "type" => "OrderedCollection",
      "orderedItems" => [bob_like()]
    })

    Entries.subscribe_to_context(@context)

    assert :ok =
             perform_job(ImportRemoteLikesWorker, %{
               "entry_uri" => @note_uri,
               "likes" => @likes_url
             })

    assert [%{author_uri: @bob}] = Likes.get_active_likes_for_entry(@note_uri)
    assert_received {:entry_liked, @note_uri, @bob}
  end

  test "tells the entry's own thread when it has no context", %{note: note} do
    note |> Ecto.Changeset.change(context: nil) |> Revix.Repo.update!()

    stub_likes(%{
      "id" => @likes_url,
      "type" => "OrderedCollection",
      "orderedItems" => [bob_like()]
    })

    Entries.subscribe_to_context(@note_uri)

    assert :ok =
             perform_job(ImportRemoteLikesWorker, %{
               "entry_uri" => @note_uri,
               "likes" => @likes_url
             })

    assert_received {:entry_liked, @note_uri, @bob}
  end

  test "tells no one when nothing new was stored" do
    stub_likes(%{"id" => @likes_url, "type" => "OrderedCollection", "totalItems" => 3})
    Entries.subscribe_to_context(@context)

    assert :ok =
             perform_job(ImportRemoteLikesWorker, %{
               "entry_uri" => @note_uri,
               "likes" => @likes_url
             })

    refute_received {:entry_liked, _, _}
  end

  test "succeeds when the collection can't be read" do
    stub_likes(500)

    assert :ok =
             perform_job(ImportRemoteLikesWorker, %{
               "entry_uri" => @note_uri,
               "likes" => @likes_url
             })

    assert Likes.count_active_likes(@note_uri) == 0
  end

  test "does nothing for an entry that's gone" do
    Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)

    assert :ok =
             perform_job(ImportRemoteLikesWorker, %{
               "entry_uri" => "https://remote.example.com/notes/gone",
               "likes" => @likes_url
             })
  end

  test "enqueues one import per entry at a time" do
    {:ok, first} = ImportRemoteLikesWorker.enqueue(@note_uri, @likes_url)
    {:ok, second} = ImportRemoteLikesWorker.enqueue(@note_uri, "#{@likes_url}?other")

    assert second.id == first.id
    assert second.conflict?
  end
end
