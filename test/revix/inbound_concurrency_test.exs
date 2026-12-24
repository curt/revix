defmodule Revix.InboundConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Revix.Ecto.Base58Id
  alias Revix.Follows
  alias Revix.Follows.Follow
  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Repo

  setup do
    id = Base58Id.autogenerate()

    follow =
      unboxed(fn ->
        Repo.insert!(%Follow{
          id: id,
          uri: "urn:follow:#{id}:1",
          follower_uri: "https://remote.example.com/users/#{id}",
          following_uri: "https://revix.example/people/#{id}",
          origin: :remote,
          accepted_at: DateTime.utc_now(:second)
        })
      end)

    on_exit(fn ->
      unboxed(fn ->
        Repo.delete_all(from f in Follow, where: f.id == ^id)
        Repo.delete_all(from j in Oban.Job, where: j.args["follow_id"] == ^id)
      end)
    end)

    %{follow: follow, supervisor: start_supervised!(Task.Supervisor)}
  end

  test "a re-follow during an Undo revives the follow", %{follow: follow} = context do
    newer = "urn:follow:#{follow.id}:2"

    assert {:ok, _} =
             while_changing(context, follow, [unfollowed_at: DateTime.utc_now(:second)], fn ->
               Follows.upsert_inbound_follow(%{
                 uri: newer,
                 follower_uri: follow.follower_uri,
                 following_uri: follow.following_uri
               })
             end)

    assert %Follow{uri: ^newer, unfollowed_at: nil} = reload(follow)
  end

  test "an Undo during a re-follow leaves the newer follow", %{follow: follow} = context do
    newer = "urn:follow:#{follow.id}:2"

    assert {:error, :not_found} =
             while_changing(context, follow, [uri: newer], fn ->
               Follows.undo_inbound_follow_by_uri(
                 follow.follower_uri,
                 follow.uri,
                 follow.following_uri
               )
             end)

    assert %Follow{uri: ^newer, unfollowed_at: nil, undone_uris: undone} = reload(follow)
    assert undone == [follow.uri]
  end

  test "an Undo during a late Follow goes back to the id replaced", %{follow: follow} = context do
    late = "urn:follow:#{follow.id}:0"

    replaced = [
      uri: late,
      earlier_uris: [follow.uri],
      uri_replaced_at: DateTime.utc_now(:second)
    ]

    assert {:error, :not_found} =
             while_changing(context, follow, replaced, fn ->
               Follows.undo_inbound_follow_by_uri(
                 follow.follower_uri,
                 late,
                 follow.following_uri
               )
             end)

    assert %Follow{uri: uri, unfollowed_at: nil, undone_uris: [^late]} = reload(follow)
    assert uri == follow.uri
  end

  test "remembering an undone id keeps one stored meanwhile", %{follow: follow} = context do
    while_changing(context, follow, [undone_uris: ["urn:a"]], fn ->
      Follows.undo_inbound_follow_by_uri(follow.follower_uri, "urn:b", follow.following_uri)
    end)

    assert reload(follow).undone_uris == ["urn:b", "urn:a"]
  end

  test "an Undo by pair finds nothing once another ended it", %{follow: follow} = context do
    assert {:error, :not_found} =
             while_changing(context, follow, [unfollowed_at: DateTime.utc_now(:second)], fn ->
               Follows.undo_inbound_follow(follow.follower_uri, follow.following_uri)
             end)
  end

  describe "likes" do
    setup do
      id = Base58Id.autogenerate()

      attrs = %{
        author_uri: "https://remote.example.com/users/#{id}",
        object_uri: "https://remote.example.com/entries/#{id}",
        like_uri: "urn:like:#{id}:1"
      }

      on_exit(fn ->
        unboxed(fn ->
          Repo.delete_all(from l in Like, where: l.author_uri == ^attrs.author_uri)
        end)
      end)

      {:ok, like} = unboxed(fn -> Likes.Inbound.upsert_like(attrs) end)
      %{like: like, attrs: attrs}
    end

    test "an Undo during a newer Like leaves it active", %{like: like, attrs: attrs} = context do
      newer = "urn:like:#{like.id}:2"

      assert {:error, :not_found} =
               while_changing(context, like, [like_uri: newer], fn ->
                 Likes.Inbound.undo_like_by_uri(attrs.author_uri, like.like_uri, attrs.object_uri)
               end)

      assert %Like{like_uri: ^newer, unliked_at: nil} = reload(like)
    end

    test "a Like during an Undo revives the like", %{like: like, attrs: attrs} = context do
      newer = "urn:like:#{like.id}:2"

      assert {:ok, _} =
               while_changing(context, like, [unliked_at: DateTime.utc_now(:second)], fn ->
                 Likes.Inbound.upsert_like(%{attrs | like_uri: newer})
               end)

      assert %Like{like_uri: ^newer, unliked_at: nil} = reload(like)
    end
  end

  # Runs `callback` on its own connection while another one holds `record`
  # changed by `fields`, committing only once `callback` waits for it.
  defp while_changing(%{supervisor: supervisor}, %schema{id: id}, fields, callback) do
    parent = self()

    change =
      on_connection(supervisor, fn ->
        Repo.transaction(fn ->
          Repo.update_all(from(r in schema, where: r.id == ^id), set: fields)
          send(parent, {:changed, backend_pid()})

          receive do
            :commit -> :ok
          after
            5_000 -> raise "test never released the change"
          end
        end)
      end)

    assert_receive {:changed, change_backend}, 2_000

    waiting =
      on_connection(supervisor, fn ->
        send(parent, {:waiting, backend_pid()})
        callback.()
      end)

    assert_receive {:waiting, waiting_backend}, 2_000
    deadline = System.monotonic_time(:millisecond) + 2_000
    unboxed(fn -> await_blocked(waiting_backend, change_backend, deadline) end)

    send(change.pid, :commit)
    assert {:ok, :ok} = Task.await(change)
    Task.await(waiting)
  end

  defp await_blocked(waiting, blocker, deadline) do
    %{rows: [[blockers]]} = Repo.query!("SELECT pg_blocking_pids($1)", [waiting])

    unless blocker in blockers do
      assert System.monotonic_time(:millisecond) < deadline, "never waited for the change"
      await_blocked(waiting, blocker, deadline)
    end
  end

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end

  defp reload(%schema{id: id}), do: unboxed(fn -> Repo.get!(schema, id) end)
  defp unboxed(callback), do: Sandbox.unboxed_run(Repo, callback)

  defp on_connection(supervisor, callback),
    do: Task.Supervisor.async_nolink(supervisor, fn -> unboxed(callback) end)
end
