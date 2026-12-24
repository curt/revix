defmodule Revix.Entries.Engagement do
  @moduledoc """
  How people have responded to entries: likes, the viewer's own among them,
  and replies, counted for a whole list at once.
  """

  import Ecto.Query

  alias Revix.Entries.Entry
  alias Revix.Likes
  alias Revix.Repo

  @doc """
  A map from each entry's URI to its `:like_count`, `:reply_count`, and
  whether `viewer_uri` likes it (`:liked`), in three queries.

  `:reply_count` is the replies at any depth that aren't deleted, as
  `Entries.Conversations` finds them, except that it also counts replies more
  than 50 levels below the thread, where that walk stops.
  """
  def for_entries([], _viewer_uri), do: %{}

  def for_entries(entries, viewer_uri) do
    uris = Enum.map(entries, & &1.uri)
    likes = Likes.count_active_likes_by_object_uris(uris)
    liked = Likes.liked_among(viewer_uri, uris)
    replies = reply_counts(uris)

    Map.new(uris, fn uri ->
      {uri,
       %{
         like_count: Map.get(likes, uri, 0),
         liked: uri in liked,
         reply_count: Map.get(replies, uri, 0)
       }}
    end)
  end

  # Walks down from every entry at once. `union` drops rows already found, so
  # reply cycles end.
  defp reply_counts(uris) do
    below =
      from n in Entry,
        join: t in "thread",
        on: n.in_reply_to_uri == t.uri,
        where: n.type == :note and n.uri != t.top_uri,
        select: %{top_uri: t.top_uri, uri: n.uri}

    thread =
      uris
      |> direct_replies()
      |> union(^filed_under(uris, dynamic([e, n], n.context == e.uri)))
      |> union(^filed_under(uris, dynamic([e, n], n.context == e.context)))
      |> union(^below)

    from(t in "thread",
      join: n in Entry,
      on: n.uri == t.uri,
      where: is_nil(n.tombstoned_at),
      group_by: t.top_uri,
      select: {t.top_uri, count()}
    )
    |> recursive_ctes(true)
    |> with_cte("thread", as: ^thread)
    |> Repo.all()
    |> Map.new()
  end

  defp direct_replies(uris), do: notes_joined(uris, dynamic([e, n], n.in_reply_to_uri == e.uri))

  # Only the top of a conversation owns its thread; a reply shares one.
  defp filed_under(uris, same_thread) do
    parent = from p in Entry, where: p.uri == parent_as(:top).in_reply_to_uri

    uris
    |> notes_joined(same_thread)
    |> where(
      [e],
      e.type in [:checkin, :post] or (e.origin == :remote and not exists(parent))
    )
  end

  defp notes_joined(uris, on) do
    from e in Entry,
      as: :top,
      join: n in Entry,
      on: ^on,
      where: e.uri in ^uris and n.type == :note and n.uri != e.uri,
      select: %{top_uri: e.uri, uri: n.uri}
  end
end
