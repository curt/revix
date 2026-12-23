defmodule Revix.Entries.InboundImportTest do
  use Revix.DataCase, async: false

  alias Revix.Entries.Entry
  alias Revix.Entries.Inbound
  alias Revix.Repo

  @actor_uri "https://remote.example.com/users/alice"
  @note_uri "https://remote.example.com/users/alice/notes/imp1"

  defp note(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => @note_uri,
        "type" => "Note",
        "content" => "<p>Hello</p>",
        "published" => "2026-05-12T10:00:00Z"
      },
      overrides
    )
  end

  setup do
    Revix.FederationFixtures.stub_actor(@actor_uri)
    {:ok, _} = Revix.Federation.Actors.get_or_fetch_person_by_uri(@actor_uri)
    :ok
  end

  describe "import_note/3" do
    test "creates a remote note and returns it" do
      assert {:ok, %Entry{uri: @note_uri, type: :note, origin: :remote, fetched_at: nil}} =
               Inbound.import_note(note(), @actor_uri)
    end

    test "records fetched_at when given" do
      at = ~U[2026-12-06 12:00:00Z]

      assert {:ok, %Entry{fetched_at: ^at}} =
               Inbound.import_note(note(), @actor_uri, fetched_at: at)

      assert %Entry{fetched_at: ^at} = Repo.get_by!(Entry, uri: @note_uri)
    end

    test "creates a checkin from one location and a start time" do
      loc = %{
        "type" => "Place",
        "id" => "https://remote.example.com/places/p1",
        "name" => "Cafe",
        "latitude" => 40.0,
        "longitude" => -105.0
      }

      assert {:ok,
              %Entry{type: :checkin, place_uri: "https://remote.example.com/places/p1"} = entry} =
               Inbound.import_note(
                 note(%{"location" => [loc], "startTime" => "2026-05-12T09:00:00Z"}),
                 @actor_uri
               )

      assert Revix.EntryPlaces.get_places_for_entry(entry.uri) == []
    end

    test "broadcasts a reply to the feed and its conversation by default" do
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")

      assert {:ok, %Entry{id: id}} =
               Inbound.import_note(
                 note(%{"context" => "https://remote.example.com/ctx"}),
                 @actor_uri
               )

      assert_received {:note_created, %Entry{id: ^id}}
    end

    test "does not broadcast to the feed when broadcast_feed is false" do
      Phoenix.PubSub.subscribe(Revix.PubSub, "feed")

      assert {:ok, _} =
               Inbound.import_note(
                 note(%{"context" => "https://remote.example.com/ctx"}),
                 @actor_uri,
                 broadcast_feed: false
               )

      refute_received {:note_created, _}
    end

    test "returns the stored entry when the URI already exists" do
      {:ok, %Entry{id: id}} = Inbound.import_note(note(), @actor_uri)

      assert {:ok, %Entry{id: ^id}} =
               Inbound.import_note(note(%{"content" => "changed"}), @actor_uri,
                 fetched_at: DateTime.truncate(DateTime.utc_now(), :second)
               )

      assert %Entry{fetched_at: nil} = Repo.get_by!(Entry, uri: @note_uri)
    end

    test "imports a PNG attachment as an image/png image" do
      Req.Test.stub(:inbound_attachment, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("content-type", "image/png")
        |> Plug.Conn.send_resp(200, File.read!("test/support/fixtures/test.png"))
      end)

      attachment = %{
        "type" => "Image",
        "url" => "https://remote.example.com/media/a.png",
        "name" => "alt"
      }

      {:ok, entry} = Inbound.import_note(note(%{"attachment" => [attachment]}), @actor_uri)

      assert [%{content_type: "image/png", alt: "alt"}] =
               Revix.Media.get_images_for_entry(entry.id)
    end

    test "imports JPEG, GIF and WebP attachments under their own types" do
      gif = Base.decode64!("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")
      webp = Base.decode64!("UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA")
      jpeg = File.read!("test/support/fixtures/test.jpg")

      for {type, extension, body} <- [
            {"image/jpeg", ".jpg", jpeg},
            {"image/gif", ".gif", gif},
            {"image/webp", ".webp", webp}
          ] do
        Req.Test.stub(:inbound_attachment, &Plug.Conn.send_resp(&1, 200, body))
        attachment = %{"type" => "Image", "url" => "https://remote.example.com/media/a"}
        overrides = %{"id" => @note_uri <> extension, "attachment" => [attachment]}

        {:ok, entry} = Inbound.import_note(note(overrides), @actor_uri)

        assert [%{content_type: ^type, file: %{file_name: "attachment" <> ^extension}}] =
                 Revix.Media.get_images_for_entry(entry.id)
      end
    end

    test "skips an attachment larger than a local upload may be" do
      png = File.read!("test/support/fixtures/test.png")

      Req.Test.stub(:inbound_attachment, fn conn ->
        Plug.Conn.send_resp(conn, 200, png <> :binary.copy("x", 20_000_000))
      end)

      attachment = %{"type" => "Image", "url" => "https://remote.example.com/media/big.png"}

      {:ok, entry} = Inbound.import_note(note(%{"attachment" => [attachment]}), @actor_uri)

      assert Revix.Media.get_images_for_entry(entry.id) == []
    end

    test "returns the changeset error when the note is invalid" do
      assert {:error, %Ecto.Changeset{}} =
               Inbound.import_note(note(%{"id" => "https://elsewhere.example/n/1"}), @actor_uri)
    end
  end
end
