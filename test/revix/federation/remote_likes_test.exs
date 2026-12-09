defmodule Revix.Federation.RemoteLikesTest do
  use Revix.DataCase, async: false

  alias Revix.Federation.RemoteLikes
  alias Revix.FederationFixtures
  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Repo

  @entry_uri "https://remote.example.com/notes/1"
  @likes_url "https://remote.example.com/notes/1/likes"
  @bob "https://remote.example.com/users/bob"
  @carol "https://other.example/users/carol"
  @now ~U[2026-12-09 12:00:00Z]

  setup do
    {:ok, _entry} =
      Revix.Entries.Inbound.create_inbound_note(%{
        uri: @entry_uri,
        url: @entry_uri,
        author_uri: "https://remote.example.com/users/alice",
        content_html: "<p>Liked</p>",
        published_at_utc: ~U[2026-12-01 10:00:00Z]
      })

    :ok
  end

  # Serves `docs` by full URL: a map is served as JSON, an integer as that
  # status, and anything else is a 404. The actors are always there, and so
  # are Bob's Likes 1 to 5 at their ids.
  defp serve(docs) do
    bob_likes = Map.new(1..5, &{"https://remote.example.com/likes/#{&1}", bob_like(&1)})

    docs =
      %{@bob => FederationFixtures.remote_actor_map(@bob)}
      |> Map.merge(bob_likes)
      |> Map.merge(Map.put(docs, @carol, FederationFixtures.remote_actor_map(@carol)))

    test_pid = self()

    Req.Test.stub(:federation, fn conn ->
      url = "https://#{conn.host}#{conn.request_path}" <> query(conn.query_string)
      send(test_pid, {:requested, url})
      respond(conn, Map.get(docs, url))
    end)
  end

  defp query(""), do: ""
  defp query(qs), do: "?" <> qs

  defp respond(conn, doc) when is_map(doc), do: Req.Test.json(conn, doc)
  defp respond(conn, status) when is_integer(status), do: Plug.Conn.send_resp(conn, status, "")
  defp respond(conn, _missing), do: Plug.Conn.send_resp(conn, 404, "")

  defp like(id, actor, overrides \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "type" => "Like",
        "actor" => actor,
        "object" => @entry_uri,
        "published" => "2026-12-02T09:30:00Z"
      },
      overrides
    )
  end

  defp bob_like(n \\ 1, overrides \\ %{}),
    do: like("https://remote.example.com/likes/#{n}", @bob, overrides)

  defp carol_like, do: like("https://other.example/likes/1", @carol)

  defp collection(items, overrides \\ %{}) do
    Map.merge(
      %{"id" => @likes_url, "type" => "OrderedCollection", "orderedItems" => items},
      overrides
    )
  end

  defp import_likes(ref, opts \\ []),
    do: RemoteLikes.import_collection(@entry_uri, ref, Keyword.put(opts, :now, @now))

  defp stored, do: Like |> Repo.all() |> Enum.map(& &1.author_uri) |> Enum.sort()

  describe "import_collection/3" do
    test "stores the Likes embedded in an inline collection" do
      serve(%{})

      assert {:ok, [%Like{} = like]} = import_likes(collection([bob_like()]))

      assert %Like{
               author_uri: @bob,
               object_uri: @entry_uri,
               like_uri: "https://remote.example.com/likes/1",
               origin: :remote,
               published_at_utc: ~U[2026-12-02 09:30:00Z],
               unliked_at: nil
             } = like

      assert Likes.count_active_likes(@entry_uri) == 1
    end

    test "reads a linked collection and follows its linked pages" do
      serve(%{
        @likes_url => collection([], %{"orderedItems" => nil, "first" => "#{@likes_url}?page=1"}),
        "#{@likes_url}?page=1" => %{
          "id" => "#{@likes_url}?page=1",
          "type" => "OrderedCollectionPage",
          "orderedItems" => [bob_like(1)],
          "next" => "#{@likes_url}?page=2"
        },
        "#{@likes_url}?page=2" => %{
          "id" => "#{@likes_url}?page=2",
          "type" => "OrderedCollectionPage",
          "items" => [carol_like()]
        },
        "https://other.example/likes/1" => carol_like()
      })

      assert {:ok, [_, _]} = import_likes(@likes_url)
      assert stored() == [@carol, @bob] |> Enum.sort()
    end

    test "reads an inline first page" do
      serve(%{})

      assert {:ok, [_]} =
               import_likes(%{
                 "type" => "Collection",
                 "first" => %{"type" => "CollectionPage", "items" => [bob_like()]}
               })

      assert stored() == [@bob]
    end

    test "fetches Likes given by id" do
      serve(%{
        "https://remote.example.com/likes/1" => bob_like(),
        "https://other.example/likes/1" => carol_like()
      })

      assert {:ok, [_, _]} =
               import_likes(
                 collection([
                   "https://remote.example.com/likes/1",
                   "https://other.example/likes/1"
                 ])
               )

      assert stored() == Enum.sort([@bob, @carol])
    end

    test "fetches an embedded Like from another host rather than trusting it" do
      serve(%{"https://other.example/likes/1" => carol_like()})

      assert {:ok, [_]} = import_likes(collection([carol_like()]))
      assert_received {:requested, "https://other.example/likes/1"}
    end

    test "fetches the Likes embedded in a linked collection rather than trusting them" do
      forged = bob_like(1, %{"id" => "https://remote.example.com/likes/forged"})
      serve(%{@likes_url => collection([forged, bob_like(2)])})

      assert {:ok, [%Like{like_uri: "https://remote.example.com/likes/2"}]} =
               import_likes(@likes_url)

      assert_received {:requested, "https://remote.example.com/likes/forged"}
    end

    test "fetches the Likes on an inline page of a linked collection" do
      forged = bob_like(1, %{"id" => "https://remote.example.com/likes/forged"})

      serve(%{
        @likes_url =>
          collection([], %{"first" => %{"type" => "CollectionPage", "items" => [forged]}})
      })

      assert {:ok, []} = import_likes(@likes_url)
    end

    test "skips an embedded Like from another host that can't be fetched" do
      serve(%{})

      assert {:ok, []} = import_likes(collection([carol_like()]))
      assert stored() == []
    end

    test "uses the import time when a Like doesn't say when it was made" do
      serve(%{})

      assert {:ok, [%Like{published_at_utc: @now}]} =
               import_likes(collection([bob_like(1, %{"published" => nil})]))
    end

    test "uses the import time when a Like's published time can't be read" do
      serve(%{})

      assert {:ok, [%Like{published_at_utc: @now}]} =
               import_likes(collection([bob_like(1, %{"published" => "yesterday"})]))
    end

    test "skips an item whose id has no host" do
      serve(%{})

      assert {:ok, []} = import_likes(collection([bob_like(1, %{"id" => "urn:uuid:1"})]))
    end

    test "skips items it can't verify" do
      {:ok, _} = Revix.Blocks.create_block(%{kind: :domain, value: "blocked.example"})
      local_like = "https://#{Revix.URLs.local_host()}/likes/x"

      serve(%{
        "https://blocked.example/likes/1" =>
          like("https://blocked.example/likes/1", "https://blocked.example/u/x")
      })

      items = [
        Map.delete(bob_like(1), "id"),
        bob_like(2, %{"type" => "Announce"}),
        bob_like(3, %{"object" => "https://remote.example.com/notes/2"}),
        bob_like(4, %{"actor" => @carol}),
        bob_like(5, %{"actor" => "https://remote.example.com/users/gone"}),
        "https://blocked.example/likes/1",
        local_like,
        42
      ]

      assert {:ok, []} = import_likes(collection(items))
      assert stored() == []
      refute_received {:requested, "https://blocked.example/likes/1"}
      refute_received {:requested, ^local_like}
    end

    test "skips a blocked liker" do
      {:ok, _} = Revix.Blocks.create_block(%{kind: :user, value: @bob})
      serve(%{})

      assert {:ok, []} = import_likes(collection([bob_like()]))
      refute_received {:requested, @bob}
    end

    test "accepts an embedded actor and object" do
      serve(%{})

      assert {:ok, [_]} =
               import_likes(
                 collection([
                   bob_like(1, %{"actor" => %{"id" => @bob}, "object" => %{"id" => @entry_uri}})
                 ])
               )
    end

    test "reads nothing from a collection on another host" do
      serve(%{"https://other.example/likes" => collection([bob_like()])})

      assert {:ok, []} = import_likes("https://other.example/likes")
      refute_received {:requested, "https://other.example/likes"}
    end

    test "reads nothing once the entry's server is blocked" do
      {:ok, _} = Revix.Blocks.create_block(%{kind: :domain, value: "remote.example.com"})
      serve(%{@likes_url => collection([bob_like()])})

      assert {:ok, []} = import_likes(@likes_url)
      refute_received {:requested, @likes_url}
    end

    test "follows no page on another host" do
      serve(%{
        "https://other.example/page" => %{"type" => "CollectionPage", "items" => [bob_like()]}
      })

      assert {:ok, []} =
               import_likes(
                 collection([], %{"orderedItems" => [], "first" => "https://other.example/page"})
               )

      refute_received {:requested, "https://other.example/page"}
    end

    test "reads at most max_pages documents" do
      serve(%{
        "#{@likes_url}?page=1" => %{
          "id" => "#{@likes_url}?page=1",
          "type" => "OrderedCollectionPage",
          "orderedItems" => [bob_like(2)],
          "next" => "#{@likes_url}?page=2"
        },
        "#{@likes_url}?page=2" => %{
          "id" => "#{@likes_url}?page=2",
          "type" => "OrderedCollectionPage",
          "orderedItems" => [carol_like()]
        },
        "https://other.example/likes/1" => carol_like()
      })

      ref = collection([], %{"first" => "#{@likes_url}?page=1"})

      assert {:ok, [_]} = import_likes(ref, max_pages: 2)
      refute_received {:requested, "#{@likes_url}?page=2"}
    end

    test "reads at most max_items items" do
      serve(%{
        "https://remote.example.com/likes/1" => bob_like(1),
        "https://other.example/likes/1" => carol_like()
      })

      items = [
        "https://remote.example.com/likes/1",
        "https://other.example/likes/1",
        "https://remote.example.com/likes/3"
      ]

      assert {:ok, [_, _]} = import_likes(collection(items), max_items: 2)
      refute_received {:requested, "https://remote.example.com/likes/3"}
    end

    test "stops at a page it has already read" do
      page = "#{@likes_url}?page=1"

      serve(%{
        page => %{
          "id" => page,
          "type" => "OrderedCollectionPage",
          "orderedItems" => [bob_like()],
          "next" => page
        }
      })

      assert {:ok, [_]} = import_likes(collection([], %{"first" => page}))
      assert_received {:requested, ^page}
      refute_received {:requested, ^page}
    end

    test "keeps what it read before a page failed" do
      serve(%{
        "#{@likes_url}?page=1" => %{
          "id" => "#{@likes_url}?page=1",
          "type" => "OrderedCollectionPage",
          "orderedItems" => [bob_like()],
          "next" => "#{@likes_url}?page=2"
        },
        "#{@likes_url}?page=2" => 500
      })

      assert {:ok, [_]} = import_likes(collection([], %{"first" => "#{@likes_url}?page=1"}))
      assert stored() == [@bob]
    end

    test "imports nothing from a collection that only counts its likes" do
      serve(%{@likes_url => %{"id" => @likes_url, "type" => "Collection", "totalItems" => 12}})

      assert {:ok, []} = import_likes(@likes_url)
    end

    test "imports nothing when the collection can't be read or is missing" do
      serve(%{@likes_url => 403})

      assert {:ok, []} = import_likes(@likes_url)
      assert {:ok, []} = import_likes(nil)
      assert {:ok, []} = import_likes(7)
    end

    test "stores a Like delivered twice once" do
      serve(%{})

      assert {:ok, [_]} = import_likes(collection([bob_like(), bob_like()]))
      assert {:ok, []} = import_likes(collection([bob_like()]))
      assert Repo.aggregate(Like, :count) == 1
    end
  end
end
