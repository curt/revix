defmodule Revix.ActivityFeed do
  @moduledoc """
  Builds the activity lists shown on the home, person, and tag pages: which
  entries and likes a viewer may see, in what order, one page at a time.
  """

  alias Revix.Entries
  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry
  alias Revix.Federation
  alias Revix.Likes
  alias Revix.People.Scope

  @doc "How many activities a feed or first page shows: `config :revix, :home`."
  def activity_limit, do: Application.get_env(:revix, :home)[:activity_limit] || 50

  @doc """
  The signed-out home feed (pages and public feeds): no comments, and no likes
  of notes, of remote entries, or by remote people. Signed-in pages use
  `build_feed_activities/3`, which adds followed remote notes: replies as
  `:comment`, top-level notes as `:note`.
  """
  def build_feed_activities(nil, limit) do
    checkins = Entries.get_recent_checkins(limit)
    posts = Entries.get_recent_posts(limit)

    likes =
      signed_out_likes(&Likes.get_recent_likes(&1, include_remote: false, before: &2), limit)

    assemble(
      [checkin: checkins, post: posts, like: likes],
      limit
    )
  end

  @doc """
  Builds one cursor-paginated page of the home activity feed.

  `cursor` is nil for the first page, or the `activity_timestamp/1` of the last
  activity on the previous page. Returns `{activities, has_more?}`. Drafts are
  only included on the first page (`cursor == nil`) since they are not a
  realistic pagination target and would otherwise be re-fetched on every page.
  """
  def build_feed_activities(scope, cursor, page_size),
    do: scope |> feed_sources(cursor, page_size + 1) |> assemble_page(page_size)

  # Drafts lead the first page only.
  defp feed_sources(scope, cursor, limit) do
    {remote_replies, remote_notes} = followed_remote_notes(scope, limit, before: cursor)

    [
      checkin: Entries.get_recent_checkins(limit, before: cursor, scope: scope),
      post: Entries.get_recent_posts(limit, before: cursor, scope: scope),
      like:
        likes_for(
          &Likes.get_recent_likes(&1, include_remote: true, before: &2),
          scope,
          limit,
          cursor
        ),
      comment:
        comments_for(
          &Entries.Notes.get_recent_notes_for_feed(&1, before: &2),
          scope,
          limit,
          cursor
        ) ++ remote_replies,
      note: remote_notes,
      draft: if(is_nil(cursor), do: get_drafts_for_scope(scope), else: [])
    ]
  end

  @doc """
  The feed tuple for a note: `{:comment, note}` for a reply, `{:note, note}`
  for a top-level (remote) note.
  """
  def note_activity(%{in_reply_to_uri: nil} = note), do: {:note, note}
  def note_activity(note), do: {:comment, note}

  defp followed_remote_notes(%{person: %{uri: uri}} = scope, limit, opts) do
    (&Entries.Notes.get_recent_followed_remote_notes(uri, &1, before: &2))
    |> comments_for(scope, limit, opts[:before])
    |> Enum.split_with(&is_binary(&1.in_reply_to_uri))
  end

  defp followed_remote_notes(_scope, _limit, _opts), do: {[], []}

  @doc """
  A person's signed-out feed: no comments, and no likes of notes. Signed-in
  pages use `build_person_activities/4`.
  """
  def build_person_activities(person, nil, limit) do
    checkins = Entries.get_recent_checkins_for_person(person, limit)
    posts = Entries.get_recent_posts_for_person(person, limit)

    likes = signed_out_likes(&Likes.get_recent_likes_for_person(person, &1, before: &2), limit)

    assemble(
      [checkin: checkins, post: posts, like: likes],
      limit
    )
  end

  @doc """
  Builds one cursor-paginated page of a person's activity feed.

  See `build_feed_activities/3` for the cursor/return-value contract.
  """
  def build_person_activities(person, scope, cursor, page_size),
    do: person |> person_sources(scope, cursor, page_size + 1) |> assemble_page(page_size)

  defp person_sources(person, scope, cursor, limit) do
    opts = [before: cursor, scope: scope]

    [
      checkin: Entries.get_recent_checkins_for_person(person, limit, opts),
      post: Entries.get_recent_posts_for_person(person, limit, opts),
      like:
        likes_for(
          &Likes.get_recent_likes_for_person(person, &1, before: &2),
          scope,
          limit,
          cursor
        ),
      comment:
        comments_for(
          &Entries.Notes.get_recent_notes_for_person_feed(person, &1, before: &2),
          scope,
          limit,
          cursor
        ),
      draft: if(is_nil(cursor), do: get_person_drafts_for_scope(person, scope), else: [])
    ]
  end

  @doc """
  The published checkins and posts with `tag` that `scope` may see, most
  recent first. Remote ones appear only to a signed-in person who follows their
  author.
  """
  def build_tag_activities(tag, scope, limit),
    do: tag |> tag_sources(scope, nil, limit) |> assemble(limit)

  @doc """
  Builds one cursor-paginated page of a tag's entries.

  See `build_feed_activities/3` for the cursor/return-value contract.
  """
  def build_tag_activities(tag, scope, cursor, page_size),
    do: tag |> tag_sources(scope, cursor, page_size + 1) |> assemble_page(page_size)

  defp tag_sources(tag, scope, cursor, limit) do
    opts = [before: cursor, viewer_uri: viewer_uri(scope), scope: scope]

    [
      checkin: Entries.get_recent_checkins_for_tag(tag, limit, opts),
      post: Entries.get_recent_posts_for_tag(tag, limit, opts)
    ]
  end

  @doc """
  Sorts a flat list of activity tuples by `activity_timestamp/1`, descending.
  """
  def group_activities(activities) do
    Enum.sort_by(activities, &activity_timestamp/1, {:desc, DateTime})
  end

  @doc """
  Slices `page_size` activities off the front of a grouped/sorted activity list,
  returning `{page, has_more?}`. Expects the list to have been fetched with a
  probe size of `page_size + 1` so the presence of that extra item indicates
  whether more activity exists beyond this page.
  """
  def take_page(activities, page_size) do
    {page, rest} = Enum.split(activities, page_size)
    {page, rest != []}
  end

  @doc """
  Returns the effective sort timestamp for an activity tuple, used both to sort
  the feed and as the cursor value for the next page.
  """
  def activity_timestamp({:checkin, e}),
    do: e.starts_at_utc || e.published_at_utc || e.updated_at

  def activity_timestamp({:post, e}), do: e.published_at_utc || e.updated_at
  def activity_timestamp({:draft, e}), do: e.updated_at
  def activity_timestamp({:comment, e}), do: e.published_at_utc || e.updated_at
  def activity_timestamp({:note, e}), do: e.published_at_utc || e.updated_at
  def activity_timestamp({:like, l}), do: l.published_at_utc || l.updated_at

  # Walk the in_reply_to chain to find the URI of the root entry (checkin or post).
  # A comment's root is its in_reply_to when that entry is not a note (i.e. a checkin or post).
  # A reply's root is found by walking up one more level.
  # Falls back to in_reply_to_uri when the chain isn't preloaded (e.g. inbound federation).
  def comment_root_uri(nil), do: nil
  def comment_root_uri(%{in_reply_to: %{type: type, uri: uri}}) when type != :note, do: uri
  def comment_root_uri(%{in_reply_to: %{type: :note} = parent}), do: comment_root_uri(parent)

  def comment_root_uri(%{in_reply_to_uri: uri}) when is_binary(uri),
    do: resolve_root_uri_from_uri(uri)

  def comment_root_uri(_), do: nil

  @doc """
  The checkin or post a comment hangs off, `:deleted_draft` when that was a
  draft since deleted, or `nil` when it isn't stored here.
  """
  def comment_root(comment), do: [find_root(comment, [])] |> settle_broken() |> hd()

  # `chain` is the notes walked through, topmost first. A chain broken by a
  # missing local parent gives `{:broken, note}`, whose context tells the root.
  defp find_root(%{in_reply_to: %{type: type} = entry}, _chain) when type != :note, do: entry

  defp find_root(%{in_reply_to: %{type: :note} = parent} = note, chain),
    do: find_root(parent, [note | chain])

  defp find_root(%{in_reply_to_uri: uri} = note, chain) when is_binary(uri),
    do: uri |> Entries.get_entry_by_uri_with_place() |> found_root(uri, [note | chain])

  defp find_root(_note, _chain), do: nil

  defp found_root({:ok, %{type: :note} = parent}, _uri, chain), do: find_root(parent, chain)
  defp found_root({:ok, entry}, _uri, _chain), do: entry

  defp found_root({:error, :not_found}, uri, chain),
    do: if(Federation.local_url?(uri), do: {:broken, Conversations.thread_witness(chain)})

  # Looks the roots of all broken chains up at once.
  defp settle_broken(roots) do
    contexts = for {:broken, %{context: context}} when is_binary(context) <- roots, do: context
    stored = contexts |> Enum.uniq() |> Conversations.thread_roots()

    Enum.map(roots, &settle(&1, stored))
  end

  defp settle({:broken, witness}, stored), do: Conversations.lost_root(witness, stored)
  defp settle(root, _stored), do: root

  # Tags each `{fetched_list}` in `sources` (a keyword list of `tag: list` pairs)
  # into `{tag, item}` tuples, concatenates, sorts by timestamp, and takes the
  # first `limit` activities. Shared by all non-paginated feed builders.
  defp assemble(sources, limit) do
    sources
    |> tag_and_concat()
    |> group_activities()
    |> Enum.take(limit)
  end

  # Same as `assemble/2` but returns `{page, has_more?}` via `take_page/2`,
  # for the cursor-paginated feed builders.
  defp assemble_page(sources, page_size) do
    sources
    |> tag_and_concat()
    |> group_activities()
    |> take_page(page_size)
  end

  defp tag_and_concat(sources) do
    Enum.flat_map(sources, fn {tag, items} -> Enum.map(items, &{tag, &1}) end)
  end

  # Signed-out lists show no likes of replies or of anything from another
  # server.
  defp private_like?(%{object: %{type: :note}}), do: true
  defp private_like?(%{object: %{origin: :remote}}), do: true
  defp private_like?(_), do: false

  defp viewer_uri(%{person: %{uri: uri}}), do: uri
  defp viewer_uri(_scope), do: nil

  @doc """
  Returns whether a like should appear in `scope`'s feed: the liked entry's
  conversation root must be visible to the scope. Likes of objects not stored
  here (nil object) are always visible.
  """
  def like_visible?(like, scope), do: visible_likes([like], scope) != []

  @doc """
  Returns whether a comment or reply should appear in `scope`'s feed, based on
  the visibility of its root entry (checkin or post).
  """
  def comment_visible?(comment, scope), do: visible_comments([comment], scope) != []

  defp visible_likes(likes, scope), do: keep_visible(likes, &like_root/1, scope)
  defp visible_comments(comments, scope), do: keep_visible(comments, &find_root(&1, []), scope)

  defp like_root(%{object: %Entry{type: :note} = note}), do: find_root(note, []) || note
  defp like_root(%{object: %Entry{} = entry}), do: entry
  defp like_root(_like), do: nil

  # Keeps the items whose root `scope` may see, checking all roots at once;
  # items without a stored root stay, unless it was a draft.
  defp keep_visible(items, root_fun, scope) do
    roots = items |> Enum.map(root_fun) |> settle_broken()

    visible =
      roots
      |> Enum.filter(&is_struct(&1, Entry))
      |> Enum.uniq_by(& &1.uri)
      |> Entries.visible_entries(scope)
      |> MapSet.new(& &1.uri)

    items
    |> Enum.zip(roots)
    |> Enum.filter(fn {_item, root} -> root_visible?(root, visible) end)
    |> Enum.map(&elem(&1, 0))
  end

  defp root_visible?(nil, _visible), do: true
  defp root_visible?(:deleted_draft, _visible), do: false
  defp root_visible?(%Entry{uri: uri}, visible), do: MapSet.member?(visible, uri)

  defp signed_out_likes(fetch, limit) do
    fill_visible(
      fetch,
      &(&1 |> Enum.reject(fn l -> private_like?(l) end) |> visible_likes(nil)),
      limit,
      nil
    )
  end

  defp likes_for(fetch, scope, limit, before),
    do: fill_visible(fetch, &visible_likes(&1, scope), limit, before)

  defp comments_for(fetch, scope, limit, before),
    do: fill_visible(fetch, &visible_comments(&1, scope), limit, before)

  @max_refills 5

  # Fetches `limit` items after the `{published_at_utc, id}` cursor, keeps the visible ones, and
  # fetches older batches until `limit` are kept or the source runs dry, so
  # hidden items never cut a page short. Gives up after `@max_refills` rounds.
  defp fill_visible(fetch, keep, limit, before),
    do: fill_visible(fetch, keep, limit, before, [], 0, @max_refills)

  defp fill_visible(fetch, keep, limit, before, chunks, kept, rounds_left) do
    batch = fetch.(limit, before)
    visible = keep.(batch)
    chunks = [visible | chunks]
    kept = kept + length(visible)

    batch
    |> next_cursor(limit, kept, rounds_left)
    |> refill(fetch, keep, limit, chunks, kept, rounds_left)
  end

  defp next_cursor(batch, limit, kept, rounds_left)
       when length(batch) == limit and kept < limit and rounds_left > 1,
       do: batch |> List.last() |> keyset()

  defp next_cursor(_batch, _limit, _kept, _rounds_left), do: nil

  defp keyset(%{published_at_utc: at, id: id}), do: {at, id}

  defp refill({%DateTime{}, _id} = before, fetch, keep, limit, chunks, kept, rounds_left),
    do: fill_visible(fetch, keep, limit, before, chunks, kept, rounds_left - 1)

  defp refill(nil, _fetch, _keep, limit, chunks, _kept, _rounds_left),
    do: chunks |> Enum.reverse() |> Enum.concat() |> Enum.take(limit)

  defp resolve_root_uri_from_uri(uri) do
    case Entries.get_entry_by_uri(uri) do
      {:ok, %{type: :note} = entry} -> comment_root_uri(entry)
      {:ok, %{uri: resolved_uri}} -> resolved_uri
      _ -> uri
    end
  end

  defp get_drafts_for_scope(%Scope{person: person}),
    do:
      Entries.get_draft_posts_for_person(person) ++ Entries.get_draft_checkins_for_person(person)

  defp get_drafts_for_scope(_), do: []

  defp get_person_drafts_for_scope(person, %Scope{person: %{uri: uri}}) when uri == person.uri,
    do:
      Entries.get_draft_posts_for_person(person) ++
        Entries.get_draft_checkins_for_person(person)

  defp get_person_drafts_for_scope(_person, _scope), do: []
end
