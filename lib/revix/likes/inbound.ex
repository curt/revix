defmodule Revix.Likes.Inbound do
  @moduledoc """
  Records likes from other servers: Like and Undo activities sent to an
  inbox, and likes imported from a remote entry's `likes` collection.
  """

  import Ecto.Query

  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Repo

  @doc """
  Records an inbound Like from a remote actor, handling re-likes correctly.

  If no like exists for the author/object pair, inserts a new one. If a like
  exists but was unliked, re-likes it (clears unliked_at, updates published_at).
  If an active like already exists, returns it unchanged (idempotent).

  Expects a map with `:author_uri`, `:object_uri`, and `:like_uri`.
  Returns `{:ok, like}` or `{:error, changeset}`.
  """
  def upsert_like(%{author_uri: author_uri, object_uri: object_uri, like_uri: like_uri}) do
    now_utc = DateTime.utc_now(:second)
    now_local = NaiveDateTime.utc_now(:second)

    attrs = %{
      author_uri: author_uri,
      object_uri: object_uri,
      origin: :remote,
      published_at_utc: now_utc,
      published_at_local: now_local,
      published_tz: "UTC"
    }

    Likes.record_like(Base58Id.autogenerate(), like_uri, attrs)
    |> tap_ok(fn like -> notifications().notify_like(like) end)
  end

  @doc """
  Stores a remote Like read from an entry's `likes` collection.

  Unlike `upsert_like/1`, this only ever inserts. Nothing is touched
  when a like by the same author on the same object is already stored, active
  or undone, or when its `like_uri` is. It doesn't notify anyone either.

  Expects `:author_uri`, `:object_uri`, `:like_uri` and `:published_at_utc`.
  The liked entry must be stored here: the like is inserted only while it
  is, so one being purged can't be left with likes.

  Returns `{:ok, like}` for a new like, `{:ok, :exists}`,
  `{:error, :not_found}` when the entry isn't stored, or
  `{:error, changeset}` when the insert fails (as when another import stored
  the same like in the meantime).
  """
  def import_like(%{
        author_uri: author_uri,
        object_uri: object_uri,
        like_uri: like_uri,
        published_at_utc: published_at_utc
      }) do
    attrs = %{
      author_uri: author_uri,
      object_uri: object_uri,
      like_uri: like_uri,
      origin: :remote,
      published_at_utc: published_at_utc,
      published_at_local: DateTime.to_naive(published_at_utc),
      published_tz: "UTC"
    }

    Repo.transaction(fn ->
      object_uri
      |> lock_entry()
      |> import_onto_entry(attrs)
      |> value_or_rollback()
    end)
  end

  # Holding a share lock on the entry until the like is in means a concurrent
  # purge either finishes first, so the entry is gone and nothing is inserted,
  # or waits and then deletes this like along with the entry.
  defp lock_entry(object_uri),
    do: Repo.exists?(from e in Entry, where: e.uri == ^object_uri, lock: "FOR SHARE")

  defp import_onto_entry(false = _entry_stored, _attrs), do: {:error, :not_found}

  defp import_onto_entry(true, attrs) do
    attrs.author_uri
    |> like_stored?(attrs.object_uri, attrs.like_uri)
    |> insert_unless_stored(attrs)
  end

  defp value_or_rollback({:ok, value}), do: value
  defp value_or_rollback({:error, reason}), do: Repo.rollback(reason)

  defp like_stored?(author_uri, object_uri, like_uri) do
    Repo.exists?(
      from l in Like,
        where:
          (l.author_uri == ^author_uri and l.object_uri == ^object_uri) or
            l.like_uri == ^like_uri
    )
  end

  defp insert_unless_stored(true = _stored, _attrs), do: {:ok, :exists}

  defp insert_unless_stored(false, attrs),
    do: %Like{} |> Like.create_changeset(attrs) |> Repo.insert()

  @doc """
  Soft-deletes `actor_uri`'s inbound Like looked up by its canonical URI. A
  like by anyone else is left alone.

  Returns `{:ok, like}` or `{:error, :not_found}`.
  """
  def undo_like_by_uri(actor_uri, like_uri)
      when is_binary(actor_uri) and is_binary(like_uri) do
    Like
    |> where([l], l.like_uri == ^like_uri and l.author_uri == ^actor_uri)
    |> where([l], is_nil(l.unliked_at))
    |> Repo.one()
    |> unlike_found()
  end

  @doc """
  Soft-deletes an inbound Like looked up by author URI and object URI.

  Used as a fallback when the Undo activity's nested object has no `id`.
  Returns `{:ok, like}` or `{:error, :not_found}`.
  """
  def undo_like(author_uri, object_uri) do
    author_uri
    |> Likes.get_active_like(object_uri)
    |> unlike_found()
  end

  defp unlike_found(nil), do: {:error, :not_found}
  defp unlike_found(%Like{} = like), do: like |> Like.unlike_changeset() |> Repo.update()

  defp notifications, do: Application.get_env(:revix, :notifications_impl, Revix.Notifications)

  defp tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  defp tap_ok(result, _fun), do: result
end
