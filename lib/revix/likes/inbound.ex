defmodule Revix.Likes.Inbound do
  @moduledoc """
  Records likes from other servers: Like and Undo activities sent to an
  inbox, and likes imported from a remote entry's `likes` collection.
  """

  import Ecto.Query

  alias Ecto.Changeset
  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.Federation.ActivityIds
  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Repo

  @doc """
  Records an inbound Like from a remote actor, handling re-likes correctly.

  If no like exists for the author/object pair, inserts a new one. If a like
  exists but was unliked, re-likes it (clears unliked_at, updates published_at).
  An active like only takes the new id. `Revix.Federation.ActivityIds` has the
  rules for ids.

  Expects a map with `:author_uri`, `:object_uri`, and `:like_uri`.
  Returns `{:ok, like}`, `{:ok, :ignored}` for a Like undone before it arrived,
  or `{:error, changeset}`.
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

    # Locked, since an Undo may be handled at the same time.
    Repo.transact(fn ->
      author_uri
      |> pair_query(object_uri)
      |> lock("FOR UPDATE")
      |> Repo.one()
      |> undone_or_record(like_uri, attrs)
    end)
    |> notify()
  end

  # Undone before it arrived, so it says nothing about the like stored now.
  defp undone_or_record(like, uri, attrs) do
    if like && ActivityIds.undone?(like, uri),
      do: {:ok, :ignored},
      else: record(like, uri, attrs)
  end

  defp record(%Like{unliked_at: nil} = like, uri, _attrs),
    do: like |> Like.replace_uri_changeset(uri) |> Repo.update()

  defp record(_none_or_undone, uri, attrs),
    do: Likes.record_like(Base58Id.autogenerate(), uri, attrs)

  defp notify({:ok, %Like{} = like} = result) do
    notifications().notify_like(like)
    result
  end

  defp notify(result), do: result

  @doc """
  Stores a remote Like read from an entry's `likes` collection.

  Unlike `upsert_like/1`, this only ever inserts. Nothing is touched
  when a like by the same author on the same object is already stored, active
  or undone, or when another of theirs has its `like_uri`. It doesn't notify anyone either.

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

    Repo.transact(fn ->
      object_uri
      |> lock_entry()
      |> import_onto_entry(attrs)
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

  defp like_stored?(author_uri, object_uri, like_uri) do
    Repo.exists?(
      from l in Like,
        where:
          l.author_uri == ^author_uri and
            (l.object_uri == ^object_uri or l.like_uri == ^like_uri)
    )
  end

  defp insert_unless_stored(true = _stored, _attrs), do: {:ok, :exists}

  defp insert_unless_stored(false, attrs),
    do: %Like{} |> Like.create_changeset(attrs) |> Repo.insert()

  @doc """
  Soft-deletes `actor_uri`'s inbound Like looked up by its id. A like by anyone
  else is left alone.

  An id that isn't the current one usually ends nothing: the like may be a
  newer one. With `object_uri`, the id is remembered, so its Like is ignored if
  it arrives late. `Revix.Federation.ActivityIds` has the rules.

  Returns `{:ok, like}` or `{:error, :not_found}`.
  """
  def undo_like_by_uri(actor_uri, like_uri, object_uri \\ nil)
      when is_binary(actor_uri) and is_binary(like_uri) do
    undoing(fn ->
      actor_uri
      |> named_query(like_uri, object_uri)
      |> lock_all()
      |> Enum.flat_map(&undo_id(&1, like_uri))
    end)
  end

  defp named_query(author_uri, like_uri, nil) do
    from l in Like,
      where: l.author_uri == ^author_uri,
      where: l.like_uri == ^like_uri or ^like_uri in l.earlier_uris
  end

  defp named_query(author_uri, like_uri, object_uri),
    do: author_uri |> named_query(like_uri, nil) |> or_where(^pair(author_uri, object_uri))

  # The likes ended: this one or none.
  defp undo_id(%Like{like_uri: uri, unliked_at: %DateTime{}}, uri), do: []

  defp undo_id(like, uri),
    do: like |> ActivityIds.undo(:like_uri, uri, active_since(like)) |> apply_undo(like)

  defp active_since(%Like{unliked_at: nil} = like), do: like.published_at_utc
  defp active_since(_ended), do: nil

  defp apply_undo(:ended, like), do: [end_like(like)]

  # Going back fails if another like took the earlier id. The savepoint keeps
  # the transaction usable.
  defp apply_undo({:kept, changeset}, like) do
    changeset
    |> Changeset.unique_constraint([:like_uri, :author_uri])
    |> Repo.update(mode: :savepoint)
    |> kept_or_end(like)
  end

  defp kept_or_end({:ok, _like}, _like_before), do: []
  defp kept_or_end({:error, _taken}, like), do: [end_like(like)]

  @doc """
  Soft-deletes an inbound Like looked up by author URI and object URI.

  Used as a fallback when the Undo activity's nested object has no `id`.
  Returns `{:ok, like}` or `{:error, :not_found}`.
  """
  def undo_like(author_uri, object_uri) do
    undoing(fn ->
      author_uri
      |> pair_query(object_uri)
      |> where([l], is_nil(l.unliked_at))
      |> lock_all()
      |> Enum.map(&end_like/1)
    end)
  end

  defp end_like(like), do: like |> Like.unlike_changeset() |> Repo.update!()

  # Commits even when nothing was undone, to keep a remembered id. Ends one like
  # at most, since an author's ids are unique.
  defp undoing(fun) do
    {:ok, ended} = Repo.transaction(fun)
    ended |> List.first() |> ended_or_not_found()
  end

  defp ended_or_not_found(nil), do: {:error, :not_found}
  defp ended_or_not_found(like), do: {:ok, like}

  defp pair_query(author_uri, object_uri), do: where(Like, ^pair(author_uri, object_uri))

  defp pair(author_uri, object_uri),
    do: dynamic([l], l.author_uri == ^author_uri and l.object_uri == ^object_uri)

  # In a fixed order, so two callers can't wait for each other.
  defp lock_all(query), do: query |> order_by(:id) |> lock("FOR UPDATE") |> Repo.all()

  defp notifications, do: Application.get_env(:revix, :notifications_impl, Revix.Notifications)
end
