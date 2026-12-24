defmodule Revix.Likes.InboundTest do
  use Revix.DataCase, async: true

  import Revix.PeopleFixtures
  import Revix.EntriesFixtures
  import Revix.PlacesFixtures

  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Repo

  setup do
    scope = person_scope_fixture()
    place = place_fixture()
    checkin = checkin_fixture(%{place_uri: place.uri})
    %{scope: scope, checkin: checkin}
  end

  describe "upsert_like/1" do
    @remote_actor "https://remote.example.com/users/alice"
    @remote_like_uri "https://remote.example.com/users/alice/likes/1"

    test "creates a new like when none exists", %{checkin: checkin} do
      assert {:ok, %Like{} = like} =
               Likes.Inbound.upsert_like(%{
                 author_uri: @remote_actor,
                 object_uri: checkin.uri,
                 like_uri: @remote_like_uri
               })

      assert like.author_uri == @remote_actor
      assert like.object_uri == checkin.uri
      assert like.like_uri == @remote_like_uri
      assert like.origin == :remote
      assert like.published_tz == "UTC"
      assert is_nil(like.unliked_at)
    end

    test "is idempotent when an active like already exists", %{checkin: checkin} do
      {:ok, original} =
        Likes.Inbound.upsert_like(%{
          author_uri: @remote_actor,
          object_uri: checkin.uri,
          like_uri: @remote_like_uri
        })

      {:ok, second} =
        Likes.Inbound.upsert_like(%{
          author_uri: @remote_actor,
          object_uri: checkin.uri,
          like_uri: @remote_like_uri
        })

      assert original.id == second.id
      assert is_nil(second.unliked_at)
    end

    test "re-likes after an unlike: clears unliked_at and updates published_at", %{
      checkin: checkin
    } do
      {:ok, like} =
        Likes.Inbound.upsert_like(%{
          author_uri: @remote_actor,
          object_uri: checkin.uri,
          like_uri: @remote_like_uri
        })

      t_original = ~U[2024-01-01 10:00:00Z]
      Revix.Repo.update!(Ecto.Changeset.change(like, published_at_utc: t_original))

      Revix.Repo.update!(Revix.Likes.Like.unlike_changeset(like))

      {:ok, re_liked} =
        Likes.Inbound.upsert_like(%{
          author_uri: @remote_actor,
          object_uri: checkin.uri,
          like_uri: @remote_like_uri
        })

      assert re_liked.id == like.id
      assert is_nil(re_liked.unliked_at)
      assert DateTime.compare(re_liked.published_at_utc, t_original) == :gt
    end
  end

  test "a like sent again after its Undo can be undone by its new id", %{} do
    attrs = %{
      author_uri: "https://remote.example.com/users/alice",
      object_uri: "https://example.com/entries/1",
      like_uri: "urn:like:1"
    }

    {:ok, like} = Likes.Inbound.upsert_like(attrs)
    {:ok, _} = Likes.Inbound.undo_like_by_uri(attrs.author_uri, "urn:like:1")
    {:ok, _} = Likes.Inbound.upsert_like(%{attrs | like_uri: "urn:like:2"})

    assert {:ok, %Like{id: id}} = Likes.Inbound.undo_like_by_uri(attrs.author_uri, "urn:like:2")
    assert id == like.id
  end

  test "a like sent again under the id of the author's other like is refused" do
    attrs = %{
      author_uri: "https://remote.example.com/users/alice",
      object_uri: "https://example.com/entries/1",
      like_uri: "urn:like:1"
    }

    {:ok, _} = Likes.Inbound.upsert_like(attrs)
    {:ok, _} = Likes.Inbound.undo_like_by_uri(attrs.author_uri, "urn:like:1")

    {:ok, _} =
      Likes.Inbound.upsert_like(%{
        attrs
        | object_uri: "https://example.com/entries/2",
          like_uri: "urn:like:2"
      })

    assert {:error, changeset} = Likes.Inbound.upsert_like(%{attrs | like_uri: "urn:like:2"})
    assert %{like_uri: ["has already been taken"]} = errors_on(changeset)
  end

  describe "undo_like_by_uri/2" do
    setup %{checkin: checkin} do
      {:ok, like} =
        Likes.Inbound.upsert_like(%{
          author_uri: "https://remote.example.com/users/alice",
          object_uri: checkin.uri,
          like_uri: "https://remote.example.com/users/alice/likes/9"
        })

      %{like: like}
    end

    test "unlikes the sender's own like", %{like: like} do
      assert {:ok, %Like{id: id, unliked_at: %DateTime{}}} =
               Likes.Inbound.undo_like_by_uri(like.author_uri, like.like_uri)

      assert id == like.id
    end

    test "leaves someone else's like alone", %{like: like} do
      assert {:error, :not_found} =
               Likes.Inbound.undo_like_by_uri("https://evil.example/users/m", like.like_uri)

      assert %Like{unliked_at: nil} = Repo.get!(Like, like.id)
    end

    test "finds nothing to undo once unliked", %{like: like} do
      {:ok, _} = Likes.Inbound.undo_like_by_uri(like.author_uri, like.like_uri)

      assert {:error, :not_found} =
               Likes.Inbound.undo_like_by_uri(like.author_uri, like.like_uri)
    end
  end

  describe "import_like/1" do
    @remote_actor "https://remote.example.com/users/alice"
    @remote_like_uri "https://remote.example.com/users/alice/likes/1"
    @liked_at ~U[2026-11-30 08:15:00Z]

    defp import_like(object_uri, overrides \\ %{}) do
      %{
        author_uri: @remote_actor,
        object_uri: object_uri,
        like_uri: @remote_like_uri,
        published_at_utc: @liked_at
      }
      |> Map.merge(overrides)
      |> Likes.Inbound.import_like()
    end

    test "stores an active remote like at its published time", %{checkin: checkin} do
      assert {:ok, %Like{} = like} = import_like(checkin.uri)

      assert %Like{
               author_uri: @remote_actor,
               object_uri: object_uri,
               like_uri: @remote_like_uri,
               origin: :remote,
               published_at_utc: @liked_at,
               published_at_local: ~N[2026-11-30 08:15:00],
               published_tz: "UTC",
               unliked_at: nil
             } = Repo.get!(Like, like.id)

      assert object_uri == checkin.uri
    end

    test "stores nothing when the liked entry isn't stored here" do
      assert {:error, :not_found} = import_like("https://remote.example.com/notes/gone")
      assert Repo.aggregate(Like, :count) == 0
    end

    test "goes by the author when an id is already used", %{checkin: checkin} do
      {:ok, _} = import_like(checkin.uri)
      other = checkin_fixture().uri

      assert {:ok, :exists} = import_like(other)

      assert {:ok, %Like{}} =
               import_like(other, %{author_uri: "https://remote.example.com/users/bob"})
    end

    test "leaves an active like as it is", %{checkin: checkin} do
      {:ok, original} = import_like(checkin.uri)

      assert {:ok, :exists} =
               import_like(checkin.uri, %{
                 like_uri: "https://remote.example.com/likes/other",
                 published_at_utc: ~U[2026-12-01 00:00:00Z]
               })

      assert [%Like{id: id, like_uri: @remote_like_uri, published_at_utc: @liked_at}] =
               Repo.all(Like)

      assert id == original.id
    end

    test "keeps an undone like undone", %{checkin: checkin} do
      {:ok, like} = import_like(checkin.uri)
      {:ok, undone} = like |> Like.unlike_changeset() |> Repo.update()

      assert {:ok, :exists} = import_like(checkin.uri)
      assert Repo.get!(Like, like.id).unliked_at == undone.unliked_at
      assert Likes.count_active_likes(checkin.uri) == 0
    end
  end
end
