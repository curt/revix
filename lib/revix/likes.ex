defmodule Revix.Likes do
  @moduledoc """
  Owns the like lifecycle, local and inbound: recording likes and unlikes and
  announcing them over PubSub, notifications, and outbound delivery. Remote
  `likes` collections are read by `Federation.RemoteLikes`.
  """

  import Ecto.Query
  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.Likes.Like
  alias Revix.People.Person
  alias Revix.People.Scope
  alias Revix.Repo
  alias Revix.Workers.DeliverLikeWorker
  alias Revix.Workers.DeliverUndoLikeWorker

  @doc """
  Likes an entry on behalf of the authenticated person.

  - Returns {:error, :self_like} if the person is the author of the object.
  - If no like record exists, creates a new one.
  - If a like record exists but was unliked, re-likes it (clears unliked_at, updates published_at).
  - If a like record exists and is active, returns it unchanged (idempotent).
  """
  def like_entry(%Scope{} = scope, object_uri, timezone)
      when is_binary(timezone) do
    author_uri = scope.person.uri

    if self_like?(author_uri, object_uri) do
      {:error, :self_like}
    else
      do_like_entry(author_uri, object_uri, timezone)
    end
  end

  defp do_like_entry(author_uri, object_uri, timezone) do
    id = Base58Id.autogenerate()
    now_utc = DateTime.utc_now(:second)
    now_local = DateTime.shift_zone!(now_utc, timezone) |> DateTime.to_naive()

    attrs = %{
      author_uri: author_uri,
      object_uri: object_uri,
      origin: :local,
      published_at_utc: now_utc,
      published_at_local: now_local,
      published_tz: timezone
    }

    perform_like_upsert(id, Revix.URLs.like_uri(id), attrs)
    |> tap_ok(&enqueue_deliver_like/1)
    |> tap_ok(&broadcast_feed({:like_created, &1}))
    |> tap_ok(fn like -> notifications().notify_like(like) end)
  end

  @doc """
  Unlikes an entry on behalf of the authenticated person.

  Sets unliked_at to the current UTC datetime. Returns {:error, :not_found} if
  there is no active like for this author/object pair.
  """
  def unlike_entry(%Scope{} = scope, object_uri) do
    author_uri = scope.person.uri

    case get_active_like(author_uri, object_uri) do
      nil ->
        {:error, :not_found}

      %Like{} = like ->
        like
        |> Like.unlike_changeset()
        |> Repo.update()
        |> tap_ok(&enqueue_deliver_undo_like/1)
    end
  end

  @doc """
  Returns all active (non-unliked) likes for a given object URI, oldest first, with authors preloaded.
  """
  def get_active_likes_for_entry(object_uri) do
    Repo.all(
      from l in Like,
        where: l.object_uri == ^object_uri and is_nil(l.unliked_at),
        order_by: [asc: l.published_at_utc],
        preload: [:author]
    )
  end

  @doc """
  Returns true if the given author_uri has an active (non-unliked) like on the given object_uri.
  Returns false if author_uri is nil.
  """
  def liked_by?(nil, _object_uri), do: false

  def liked_by?(author_uri, object_uri) do
    Repo.exists?(
      from l in Like,
        where:
          l.author_uri == ^author_uri and l.object_uri == ^object_uri and is_nil(l.unliked_at)
    )
  end

  @doc """
  Returns the count of active (non-unliked) likes for a given object URI.
  """
  def count_active_likes(object_uri) do
    Repo.one(
      from l in Like,
        where: l.object_uri == ^object_uri and is_nil(l.unliked_at),
        select: count()
    )
  end

  @doc """
  Returns a map of %{object_uri => [like, ...]} for active likes, given a list of object URIs.
  Likes have :author preloaded. URIs with zero likes are not included in the map.
  """
  def get_active_likes_by_object_uris([]), do: %{}

  def get_active_likes_by_object_uris(uris) do
    Repo.all(
      from l in Like,
        where: l.object_uri in ^uris and is_nil(l.unliked_at),
        order_by: [desc: l.published_at_utc],
        preload: [:author]
    )
    |> Enum.group_by(& &1.object_uri)
  end

  @doc """
  Returns the distinct author URIs of active likes on any of the given object URIs.
  """
  def liker_uris_for_objects([]), do: []

  def liker_uris_for_objects(object_uris) do
    Repo.all(
      from l in Like,
        where: l.object_uri in ^object_uris and is_nil(l.unliked_at),
        distinct: true,
        select: l.author_uri
    )
  end

  @doc """
  Returns a map of %{object_uri => count} for active likes, given a list of object URIs.
  URIs with zero likes are not included in the map.
  """
  def count_active_likes_by_object_uris([]), do: %{}

  def count_active_likes_by_object_uris(uris) do
    Repo.all(
      from l in Like,
        where: l.object_uri in ^uris and is_nil(l.unliked_at),
        group_by: l.object_uri,
        select: {l.object_uri, count()}
    )
    |> Map.new()
  end

  @doc """
  Returns `{:ok, like}` for a like made on this site, active or not, or
  `{:error, :not_found}`.
  """
  def get_local_like(id) do
    like_ok_or_not_found(Repo.get_by(Like, id: id, origin: :local))
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  @doc """
  Returns a like by id with author preloaded and the liked object enriched.

  Returns nil if not found or inactive.
  """
  def get_like_with_object(id) do
    Like
    |> where([l], l.id == ^id and is_nil(l.unliked_at))
    |> with_like_preloads()
    |> Repo.one()
    |> case do
      nil -> nil
      like -> like |> List.wrap() |> enrich_with_objects() |> hd()
    end
  end

  @doc """
  Returns recent active likes for the activity feed, ordered by published_at_utc descending.
  Authors are preloaded. The liked object entry (if local) is also preloaded via :object.

  Options:
    - `:include_remote` — when `true`, includes likes with `origin: :remote`
      on local entries (default: `false`)
  """
  def get_recent_likes(limit \\ 50, opts \\ []) do
    from(l in Like, as: :like)
    |> active_likes()
    |> maybe_include_remote(Keyword.get(opts, :include_remote, false))
    |> maybe_before_recency(Keyword.get(opts, :before))
    |> order_likes_by_recency()
    |> limit(^limit)
    |> with_like_preloads()
    |> Repo.all()
    |> enrich_with_objects()
  end

  @doc """
  Returns recent active likes by the given person, ordered by published_at_utc descending,
  leaving out remote likes on remote entries. Authors are preloaded. The liked object
  entry (if local) is also preloaded via :object.
  """
  def get_recent_likes_for_person(%Person{} = person, limit \\ 50, opts \\ []) do
    from(l in Like, as: :like)
    |> active_likes()
    |> where([l], l.author_uri == ^person.uri)
    |> listable()
    |> maybe_before_recency(Keyword.get(opts, :before))
    |> order_likes_by_recency()
    |> maybe_limit(limit)
    |> with_like_preloads()
    |> Repo.all()
    |> enrich_with_objects()
  end

  @doc """
  Likes an entry and broadcasts the event on the given context topic.

  `context_uri` is the checkin URI (the `context` field of the liked entry).
  """
  def like_entry(%Scope{} = scope, object_uri, timezone, context_uri)
      when is_binary(timezone) and is_binary(context_uri) do
    result = like_entry(scope, object_uri, timezone)

    with {:ok, like} <- result do
      broadcast_context(context_uri, {:entry_liked, object_uri, scope.person.uri})
      {:ok, like}
    end
  end

  @doc """
  Unlikes an entry and broadcasts the event on the given context topic.
  """
  def unlike_entry(%Scope{} = scope, object_uri, context_uri) when is_binary(context_uri) do
    result = unlike_entry(scope, object_uri)

    with {:ok, like} <- result do
      broadcast_context(context_uri, {:entry_unliked, object_uri, scope.person.uri})
      {:ok, like}
    end
  end

  @doc """
  Records an inbound Like from a remote actor, handling re-likes correctly.

  If no like exists for the author/object pair, inserts a new one. If a like
  exists but was unliked, re-likes it (clears unliked_at, updates published_at).
  If an active like already exists, returns it unchanged (idempotent).

  Expects a map with `:author_uri`, `:object_uri`, and `:like_uri`.
  Returns `{:ok, like}` or `{:error, changeset}`.
  """
  def upsert_inbound_like(%{author_uri: author_uri, object_uri: object_uri, like_uri: like_uri}) do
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

    perform_like_upsert(Base58Id.autogenerate(), like_uri, attrs)
    |> tap_ok(fn like -> notifications().notify_like(like) end)
  end

  @doc """
  Stores a remote Like read from an entry's `likes` collection.

  Unlike `upsert_inbound_like/1`, this only ever inserts. Nothing is touched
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
  def import_remote_like(%{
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
  def undo_inbound_like_by_uri(actor_uri, like_uri)
      when is_binary(actor_uri) and is_binary(like_uri) do
    Like
    |> where([l], l.like_uri == ^like_uri and l.author_uri == ^actor_uri)
    |> active_likes()
    |> Repo.one()
    |> unlike_found()
  end

  @doc """
  Soft-deletes an inbound Like looked up by author URI and object URI.

  Used as a fallback when the Undo activity's nested object has no `id`.
  Returns `{:ok, like}` or `{:error, :not_found}`.
  """
  def undo_inbound_like(author_uri, object_uri) do
    author_uri
    |> get_active_like(object_uri)
    |> unlike_found()
  end

  defp unlike_found(nil), do: {:error, :not_found}
  defp unlike_found(%Like{} = like), do: like |> Like.unlike_changeset() |> Repo.update()

  # Private helpers

  defp like_ok_or_not_found(nil), do: {:error, :not_found}
  defp like_ok_or_not_found(%Like{} = like), do: {:ok, like}

  defp broadcast_context(context_uri, event) do
    Phoenix.PubSub.broadcast(Revix.PubSub, "context:#{context_uri}", event)
  end

  defp broadcast_feed(event) do
    Phoenix.PubSub.broadcast(Revix.PubSub, "feed", event)
  end

  defp active_likes(query), do: where(query, [l], is_nil(l.unliked_at))

  defp local_likes(query), do: where(query, [l], l.origin == :local)

  defp maybe_include_remote(query, true), do: listable(query)
  defp maybe_include_remote(query, false), do: local_likes(query)

  # Remote likes on remote entries (imported from a fetched entry's `likes`
  # collection) stay off activity lists: those entries are hidden from most
  # viewers, and their likers are strangers here.
  defp listable(query) do
    where(
      query,
      [l],
      l.origin == :local or
        exists(
          from e in Entry, where: e.uri == parent_as(:like).object_uri and e.origin == :local
        )
    )
  end

  defp order_likes_by_recency(query),
    do: order_by(query, [l], desc: l.published_at_utc, desc: l.id)

  defp with_like_preloads(query), do: preload(query, [:author])

  defp maybe_limit(query, limit) when is_integer(limit), do: limit(query, ^limit)
  defp maybe_limit(query, _), do: query

  defp maybe_before_recency(query, %DateTime{} = before),
    do: where(query, [l], l.published_at_utc < ^before)

  # Keyset cursor: strictly after `{published_at_utc, id}` in recency order.
  defp maybe_before_recency(query, {%DateTime{} = at, id}),
    do:
      where(
        query,
        [l],
        l.published_at_utc < ^at or (l.published_at_utc == ^at and l.id < ^id)
      )

  defp maybe_before_recency(query, _before), do: query

  defp enrich_with_objects(likes) do
    object_uris = likes |> Enum.map(& &1.object_uri) |> Enum.uniq()

    entries =
      Repo.all(
        from e in Entry,
          where: e.uri in ^object_uris,
          preload: [:author, :place, in_reply_to: [:place, in_reply_to: [:place]]]
      )
      |> Map.new(fn e -> {e.uri, e} end)

    Enum.map(likes, fn like -> Map.put(like, :object, Map.get(entries, like.object_uri)) end)
  end

  defp perform_like_upsert(new_id, new_like_uri, attrs) do
    case get_like(attrs.author_uri, attrs.object_uri) do
      nil ->
        %Like{id: new_id}
        |> Like.create_changeset(Map.put(attrs, :like_uri, new_like_uri))
        |> Repo.insert()

      %Like{unliked_at: nil} = like ->
        {:ok, like}

      %Like{} = like ->
        like
        |> Like.re_like_changeset(
          Map.take(attrs, [:published_at_utc, :published_at_local, :published_tz])
        )
        |> Repo.update()
    end
  end

  defp get_like(author_uri, object_uri) do
    Repo.one(
      from l in Like,
        where: l.author_uri == ^author_uri and l.object_uri == ^object_uri
    )
  end

  defp get_active_like(author_uri, object_uri) do
    Repo.one(
      from l in Like,
        where:
          l.author_uri == ^author_uri and l.object_uri == ^object_uri and is_nil(l.unliked_at)
    )
  end

  defp self_like?(author_uri, object_uri) do
    Repo.exists?(from e in Entry, where: e.uri == ^object_uri and e.author_uri == ^author_uri)
  end

  defp enqueue_deliver_like(like) do
    %{"like_id" => like.id}
    |> DeliverLikeWorker.new()
    |> Oban.insert()
  end

  defp notifications, do: Application.get_env(:revix, :notifications_impl, Revix.Notifications)

  defp enqueue_deliver_undo_like(like) do
    %{"like_id" => like.id}
    |> DeliverUndoLikeWorker.new()
    |> Oban.insert()
  end

  defp tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  defp tap_ok(result, _fun), do: result
end
