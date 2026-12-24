defmodule Revix.Entries.Query do
  @moduledoc false
  # Query building blocks shared by Revix.Entries, its submodules, and other
  # contexts that list entries.
  import Ecto.Query
  alias Revix.Entries.Entry
  alias Revix.Media.EntryImage

  def maybe_limit(query, limit) when is_integer(limit), do: limit(query, ^limit)

  def maybe_limit(query, _limit), do: query

  def maybe_before_recency(query, %DateTime{} = before),
    do: where(query, [e], e.starts_at_utc < ^before)

  def maybe_before_recency(query, _before), do: query

  def maybe_before_published(query, %DateTime{} = before),
    do: where(query, [e], e.published_at_utc < ^before)

  # Keyset cursor: strictly after `{published_at_utc, id}` in `order_by_published/1`.
  def maybe_before_published(query, {%DateTime{} = at, id}),
    do:
      where(
        query,
        [e],
        e.published_at_utc < ^at or (e.published_at_utc == ^at and e.id < ^id)
      )

  def maybe_before_published(query, _before), do: query

  def local_checkins(query) do
    where(query, [e], e.origin == :local and e.type == :checkin)
  end

  def local_comments(query) do
    where(query, [e], e.type == :note and e.origin == :local and is_nil(e.tombstoned_at))
  end

  def local_posts(query) do
    where(query, [e], e.origin == :local and e.type == :post)
  end

  @doc """
  Keeps local entries, plus remote ones by authors `viewer_uri` follows (an
  accepted, active follow). With no viewer, only local entries.
  """
  def visible_to(query, nil), do: where(query, [e], e.origin == :local)

  def visible_to(query, viewer_uri) when is_binary(viewer_uri) do
    where(query, [e], e.origin == :local or e.author_uri in subquery(followed_by(viewer_uri)))
  end

  @doc """
  Keeps entries `scope` may see by visibility: public ones for everyone,
  instance ones for anyone signed in, followers ones for accepted followers,
  and everything for the author and its companions. Pair with published/live
  filters.
  """
  def audience(query, %Revix.People.Scope{person: %{uri: viewer_uri}}) do
    where(
      query,
      [e],
      e.visibility in [:public, :instance] or e.author_uri == ^viewer_uri or
        (e.visibility == :followers and e.author_uri in subquery(followed_by(viewer_uri))) or
        e.uri in subquery(companion_on(viewer_uri))
    )
  end

  def audience(query, _scope), do: where(query, [e], e.visibility == :public)

  @doc "Remote notes, not deleted, by authors `viewer_uri` follows."
  def followed_remote_notes(query, viewer_uri) do
    where(
      query,
      [e],
      e.type == :note and e.origin == :remote and is_nil(e.tombstoned_at) and
        e.author_uri in subquery(followed_by(viewer_uri))
    )
  end

  @doc "Keeps entries by `viewer_uri` or by someone they follow (accepted, active)."
  def by_self_or_followed(query, viewer_uri) do
    where(
      query,
      [e],
      e.author_uri == ^viewer_uri or e.author_uri in subquery(followed_by(viewer_uri))
    )
  end

  @doc """
  Keeps what stands on its own: check-ins, posts, and remote notes that reply
  to nothing, which is how other servers' posts arrive.
  """
  def top_level(query) do
    where(
      query,
      [e],
      e.type in [:checkin, :post] or
        (e.type == :note and e.origin == :remote and is_nil(e.in_reply_to_uri))
    )
  end

  defp companion_on(viewer_uri) do
    from ep in Revix.EntryPeople.EntryPerson,
      where: ep.person_uri == ^viewer_uri and ep.type == ^:companion,
      select: ep.entry_uri
  end

  defp followed_by(viewer_uri) do
    from f in Revix.Follows.Follow,
      where: f.follower_uri == ^viewer_uri,
      where: is_nil(f.unfollowed_at) and not is_nil(f.accepted_at),
      select: f.following_uri
  end

  def published_posts(query) do
    where(query, [e], not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at))
  end

  def published_checkins(query) do
    where(query, [e], not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at))
  end

  def draft_posts(query), do: where(query, [e], is_nil(e.published_at_utc))

  def order_by_recency(query) do
    order_by(query, [e], desc: e.starts_at_utc)
  end

  def order_by_published(query) do
    order_by(query, [e], desc: e.published_at_utc, desc: e.id)
  end

  def with_checkin_preloads(query) do
    preloads = [
      :author,
      :place,
      companions: [:person],
      entry_images: ordered_entry_images_query(),
      tags: ordered_tags_query()
    ]

    preload(query, ^preloads)
  end

  def with_comment_preloads(query) do
    preload(query, [:author, in_reply_to: [:author, :place, in_reply_to: [:author, :place]]])
  end

  def with_post_preloads(query) do
    preloads = [
      :author,
      companions: [:person],
      entry_places: [:place],
      entry_images: ordered_entry_images_query(),
      entry_traces: [trace: :author],
      tags: ordered_tags_query()
    ]

    preload(query, ^preloads)
  end

  @doc "Preloads to show an entry of any type."
  def with_entry_preloads(query) do
    preloads = [
      :author,
      :place,
      companions: [:person],
      entry_places: [:place],
      entry_images: ordered_entry_images_query(),
      tags: ordered_tags_query()
    ]

    preload(query, ^preloads)
  end

  def ordered_tags_query do
    from(t in Revix.Tags.Tag, order_by: [asc: fragment("lower(?)", t.name), asc: t.id])
  end

  def ordered_entry_images_query do
    from(ei in EntryImage, order_by: [asc: ei.position], preload: [image: :dimensions])
  end

  def entry_ok_or_not_found(%Entry{} = entry), do: {:ok, entry}

  def entry_ok_or_not_found(nil), do: {:error, :not_found}
end
