defmodule Revix.Likes do
  @moduledoc """
  Likes as people here make and see them: liking and unliking, with the
  delivery, PubSub and notifications that follow, and reading likes for
  display. Likes from other servers come in through `Likes.Inbound`.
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

    record_like(id, Revix.URLs.like_uri(id), attrs)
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

  @doc "The URIs among `object_uris` that `author_uri` likes now, as a set."
  def liked_among(_author_uri, []), do: MapSet.new()

  def liked_among(author_uri, object_uris) do
    Like
    |> active_likes()
    |> where([l], l.author_uri == ^author_uri and l.object_uri in ^object_uris)
    |> select([l], l.object_uri)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Active likes of `object_uri` by people stored here, latest first, with
  their authors. Opts: `:limit` (default 50) and `:before`, the
  `{published_at_utc, id}` of the last like already read.
  """
  def list_likes(object_uri, opts \\ []) do
    Like
    |> active_likes()
    |> where([l], l.object_uri == ^object_uri)
    |> join(:inner, [l], p in assoc(l, :author))
    |> maybe_before_recency(Keyword.get(opts, :before))
    |> order_likes_by_recency()
    |> limit(^Keyword.get(opts, :limit, 50))
    |> preload([_l, p], author: p)
    |> Repo.all()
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
  `{:error, :not_found}`. `token` is the last segment of the like's URI: its id
  at first, but a re-like mints a new one.
  """
  def get_local_like(token) do
    like_ok_or_not_found(Repo.get_by(Like, like_uri: Revix.URLs.like_uri(token), origin: :local))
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

  @doc """
  Stores a like for `attrs`' author and object: a new one with `new_id` and
  `new_like_uri`, a re-like of an undone one under `new_like_uri`, or the
  active one unchanged.
  """
  def record_like(new_id, new_like_uri, attrs) do
    case get_like(attrs.author_uri, attrs.object_uri) do
      nil ->
        %Like{id: new_id}
        |> Like.create_changeset(Map.put(attrs, :like_uri, new_like_uri))
        |> Repo.insert()

      %Like{unliked_at: nil} = like ->
        {:ok, like}

      %Like{} = like ->
        like
        |> Like.re_like_changeset(Map.put(attrs, :like_uri, new_like_uri))
        |> Repo.update()
    end
  end

  defp get_like(author_uri, object_uri) do
    Repo.one(
      from l in Like,
        where: l.author_uri == ^author_uri and l.object_uri == ^object_uri
    )
  end

  @doc "`author_uri`'s active like of `object_uri`, or nil."
  def get_active_like(author_uri, object_uri) do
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
    %{"like_id" => like.id, "like_uri" => like.like_uri}
    |> DeliverLikeWorker.new()
    |> Oban.insert()
  end

  defp notifications, do: Application.get_env(:revix, :notifications_impl, Revix.Notifications)

  defp enqueue_deliver_undo_like(like) do
    %{"like_id" => like.id, "like_uri" => like.like_uri}
    |> DeliverUndoLikeWorker.new()
    |> Oban.insert()
  end

  defp tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  defp tap_ok(result, _fun), do: result
end
