defmodule Revix.Entries.Notes do
  @moduledoc """
  Notes: replies to checkins, posts, and other notes. Creating and editing
  them, and the queries for conversations and feeds.
  """
  import Ecto.Query
  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.People.Person
  alias Revix.Repo
  import Revix.Entries.Query
  import Revix.Entries.Events

  @doc """
  Counts local, non-tombstoned comments (notes). Used for the NodeInfo
  `usage.localComments` figure.
  """
  def count_local_notes do
    Entry
    |> local_comments()
    |> Repo.aggregate(:count)
  end

  @doc """
  Creates a local reply to `parent`, which may be a checkin, a post, or another
  note. The reply joins the parent's thread unless `:context` names the thread
  to put it in, as the conversation view does so a reply always shows on the
  page it was written on. `allow_empty_content: true` permits a reply with no
  text (one with images); `announce: false` skips `announce_note_created/1` so
  the caller can attach images first.
  """
  def create_reply(scope, parent, attrs, uri_fn, url_fn, opts \\ []) do
    context_uri =
      Keyword.get_lazy(opts, :context, fn -> parent.context || parent.in_reply_to_uri end)

    create_local_note(scope, parent.uri, context_uri, attrs, {uri_fn, url_fn}, opts)
  end

  defp create_local_note(scope, in_reply_to_uri, context_uri, attrs, {uri_fn, url_fn}, opts) do
    id = Base58Id.autogenerate()

    %Entry{
      id: id,
      type: :note,
      origin: :local,
      uri: uri_fn.(id),
      url: url_fn.(id),
      author_uri: scope.person.uri,
      in_reply_to_uri: in_reply_to_uri,
      context: context_uri
    }
    |> Entry.comment_changeset(attrs, Keyword.take(opts, [:allow_empty_content]))
    |> validate_comment_length(note_max_length(scope))
    |> Repo.insert()
    |> maybe_announce_created(Keyword.get(opts, :announce, true))
  end

  defp validate_comment_length(changeset, nil), do: changeset

  defp validate_comment_length(changeset, max_length),
    do: Ecto.Changeset.validate_length(changeset, :content, max: max_length)

  defp maybe_announce_created({:ok, note}, true), do: announce_note_created(note)
  defp maybe_announce_created(result, _announce), do: result

  @doc """
  Broadcasts a new local comment, enqueues its federated Create and notifies
  the person it replies to. `create_reply/6` does this itself unless it is
  given `announce: false`, which lets a caller attach images first so the
  Create carries them.
  """
  def announce_note_created(%Entry{} = note) do
    note = Repo.preload(note, :author)
    broadcast_context(note.context, {:note_created, note})
    broadcast_feed({:note_created, note})
    enqueue_deliver_entry(note, "Create")
    notifications().notify_reply(note)
    {:ok, note}
  end

  @doc """
  Deletes a reply created with `announce: false` that is not going to be
  announced after all. Nothing was broadcast or delivered for it, so nothing
  needs retracting.
  """
  def discard_unannounced_note(%Entry{type: :note} = note), do: Repo.delete(note)

  def note_max_length(%{role: :owner}), do: nil

  def note_max_length(_scope),
    do: Application.get_env(:revix, :entry)[:comment_max_length] || 2000

  @max_depth 50

  @doc """
  Loads every note in the conversation under `root`, oldest first: the notes in
  its thread, those replying to it directly, and the replies below any of
  them. Some servers send replies with no thread, so the walk down follows
  `in_reply_to_uri` for up to #{@max_depth} levels.
  """
  def get_conversation(%Entry{uri: root_uri, context: context_uri}) do
    in_thread =
      in_context(
        dynamic([e], e.context == ^root_uri or e.in_reply_to_uri == ^root_uri),
        context_uri
      )

    thread_uris =
      Repo.all(
        from e in Entry,
          where: e.type == :note and e.uri != ^root_uri,
          where: ^in_thread,
          select: e.uri
      )

    uris = with_replies_below(MapSet.new(thread_uris), thread_uris, @max_depth)

    Repo.all(
      from e in Entry,
        where: e.uri in ^MapSet.to_list(uris),
        order_by: [asc: e.published_at_utc],
        preload: [:author, in_reply_to: :author, entry_images: ^ordered_entry_images_query()]
    )
  end

  # A top-level remote note may have no context of its own.
  defp in_context(in_thread, nil), do: in_thread

  defp in_context(in_thread, context_uri),
    do: dynamic([e], ^in_thread or e.context == ^context_uri)

  defp with_replies_below(uris, [], _levels_left), do: uris
  defp with_replies_below(uris, _parents, 0), do: uris

  defp with_replies_below(uris, parent_uris, levels_left) do
    replies =
      Repo.all(
        from e in Entry,
          where:
            e.type == :note and e.in_reply_to_uri in ^parent_uris and
              e.uri not in ^MapSet.to_list(uris),
          select: e.uri
      )

    with_replies_below(MapSet.union(uris, MapSet.new(replies)), replies, levels_left - 1)
  end

  @doc """
  The visibility of the checkin or post `entry`'s conversation hangs off; an
  entry whose root can't be found keeps its own.
  """
  def conversation_visibility(%Entry{} = entry),
    do: addressed_as_conversation(entry).visibility

  @doc """
  `entry` as its conversation addresses it: a reply takes its root checkin or
  post's visibility and, under a non-public root, goes to the root author's
  followers (`:audience_author`). Other entries, and replies whose root can't
  be found, come back as they are.
  """
  def addressed_as_conversation(%Entry{type: :note} = note),
    do: note |> ancestor_chain() |> address_by_root(note)

  def addressed_as_conversation(%Entry{} = entry), do: entry

  # Replies are stored public, so a public root leaves them as they are.
  defp address_by_root({:ok, %Entry{visibility: :public}, _ancestors}, note), do: note

  defp address_by_root({:ok, %Entry{} = root, _ancestors}, note),
    do: %{note | visibility: root.visibility, audience_author: Repo.preload(root, :author).author}

  defp address_by_root(_no_root, note), do: note

  @doc """
  Walks up from `note` to the checkin or post its conversation hangs off.

  Returns `{:ok, root, ancestors}`, where `ancestors` are the notes between the
  root and `note`, oldest first. A remote note with no stored parent (a
  top-level remote note, or one whose parent was never fetched) is the root of
  its own conversation. Federated notes can form cycles or very long chains, so
  the walk gives up with `{:error, :not_found}` after `max_depth` lookups, as it
  does when a local note's parent is missing.
  """
  def ancestor_chain(entry, max_depth \\ @max_depth)

  def ancestor_chain(%Entry{type: type} = root, _max_depth) when type in [:checkin, :post],
    do: {:ok, Repo.preload(root, [:author, :place]), []}

  def ancestor_chain(%Entry{in_reply_to_uri: parent_uri} = note, max_depth) do
    walk_to_root(parent_uri, max_depth, [], note)
  end

  # `below` is the note whose parent is being looked up.
  defp walk_to_root(nil, _hops_left, ancestors, below), do: top_note_root(below, ancestors)
  defp walk_to_root(_uri, 0, _ancestors, _below), do: {:error, :not_found}

  defp walk_to_root(uri, hops_left, ancestors, below) do
    Entry
    |> where([e], e.uri == ^uri)
    |> Repo.one()
    |> root_or_parent(hops_left - 1, ancestors, below)
  end

  defp root_or_parent(%Entry{type: type} = root, _hops_left, ancestors, _below)
       when type in [:checkin, :post] do
    root = Repo.preload(root, [:author, :place])
    {:ok, root, preload_for_display(ancestors)}
  end

  defp root_or_parent(%Entry{in_reply_to_uri: parent_uri} = note, hops_left, ancestors, _below),
    do: walk_to_root(parent_uri, hops_left, [note | ancestors], note)

  defp root_or_parent(nil, _hops_left, ancestors, below), do: top_note_root(below, ancestors)

  defp top_note_root(%Entry{origin: :remote, type: :note} = top, ancestors) do
    root = Repo.preload(top, [:author, :place])
    {:ok, root, preload_for_display(List.delete(ancestors, top))}
  end

  defp top_note_root(_below, _ancestors), do: {:error, :not_found}

  @doc """
  The note, or the remote checkin, a `/notes/:id` page shows, with its author,
  place and images.
  """
  def get_note_page_entry(id) do
    Entry
    |> where([e], e.id == ^id)
    |> where([e], e.type == :note or (e.type == :checkin and e.origin == :remote))
    |> preload([:author, :place, entry_images: ^ordered_entry_images_query()])
    |> Repo.one()
    |> entry_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  @doc """
  The entry `entry` replies to, with its author preloaded, when that entry is
  stored here and came from another server, and its author isn't blocked;
  otherwise `nil`. A local reply to it is addressed and delivered to that
  author too.
  """
  def remote_parent(%Entry{in_reply_to_uri: nil}), do: nil

  def remote_parent(%Entry{in_reply_to_uri: parent_uri}) do
    Entry
    |> where([e], e.uri == ^parent_uri and e.origin == :remote)
    |> preload(:author)
    |> Repo.one()
    |> unless_author_blocked()
  end

  defp unless_author_blocked(nil), do: nil

  defp unless_author_blocked(%Entry{author_uri: author_uri} = parent),
    do: unless_blocked(Revix.Blocks.blocked?(author_uri), parent)

  defp unless_blocked(true, _parent), do: nil
  defp unless_blocked(false, parent), do: parent

  @doc """
  The URI a conversation is filed under: the root's `context`, or for a remote
  root that came with none, its own URI (which is what replies to it take as
  their context).
  """
  def thread_uri(%Entry{context: nil, uri: uri}), do: uri
  def thread_uri(%Entry{context: context}), do: context

  @doc """
  Broadcasts `event` to the note's own thread and, when it differs, to the
  thread of the entry its conversation hangs off. A conversation view listens
  on the entry's thread, so this lets it hear about replies that arrive filed
  in another thread or in none.
  """
  def broadcast_to_conversation(%Entry{} = note, event) do
    [note.context | root_context(ancestor_chain(note))]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.each(&broadcast_context(&1, event))
  end

  defp root_context({:ok, root, _ancestors}), do: [thread_uri(root)]
  defp root_context({:error, :not_found}), do: []

  @doc """
  Preloads what a note row shows: its author and its images, in order.
  """
  def preload_for_display(notes),
    do: Repo.preload(notes, [:author, entry_images: ordered_entry_images_query()])

  def get_replies_for_entry(object_uri) do
    Entry
    |> local_comments()
    |> where([e], e.in_reply_to_uri == ^object_uri)
    |> order_by([e], asc: e.published_at_utc)
    |> preload(:author)
    |> Repo.all()
  end

  def get_note(id) do
    Entry
    |> where([e], e.id == ^id and e.type == :note)
    |> Repo.one()
    |> entry_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  def get_note_with_author(id) do
    Entry
    |> where([e], e.id == ^id and e.type == :note)
    |> preload([:author, entry_images: ^ordered_entry_images_query()])
    |> Repo.one()
    |> entry_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  def get_note_for_feed(id) do
    Entry
    |> where([e], e.id == ^id and e.type == :note)
    |> with_comment_preloads()
    |> Repo.one()
    |> entry_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  def change_note_for_update(%Entry{} = entry) do
    Entry.update_comment_changeset(entry, %{})
  end

  @doc """
  Saves an edit to a local comment. `allow_empty_content: true` lets the text
  be blank, for a comment that keeps at least one image. `announce: false`
  skips the broadcast and the federated Update so a caller can change the
  comment's images first and then call `announce_note_updated/1`.
  """
  def update_note(scope, %Entry{} = entry, attrs, opts \\ []) do
    entry
    |> Entry.update_comment_changeset(attrs, Keyword.take(opts, [:allow_empty_content]))
    |> validate_comment_length(note_max_length(scope))
    |> Repo.update()
    |> maybe_announce_updated(Keyword.get(opts, :announce, true))
  end

  defp maybe_announce_updated({:ok, updated}, true), do: announce_note_updated(updated)
  defp maybe_announce_updated(result, _announce), do: result

  def announce_note_updated(%Entry{} = updated) do
    broadcast_to_conversation(updated, {:note_updated, updated})
    enqueue_deliver_entry(updated, "Update")
    {:ok, updated}
  end

  def get_recent_notes_for_person(%Person{} = person, opts \\ []) do
    Entry
    |> local_comments()
    |> where([e], e.author_uri == ^person.uri)
    |> order_by_published()
    |> maybe_limit(Keyword.get(opts, :limit, 50))
    |> with_comment_preloads()
    |> Repo.all()
  end

  def get_recent_notes_for_feed(limit \\ 50, opts \\ []) do
    Entry
    |> local_comments()
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_comment_preloads()
    |> Repo.all()
  end

  @doc """
  Remote notes by authors `viewer_uri` follows, for that person's home feed,
  most recent first.
  """
  def get_recent_followed_remote_notes(viewer_uri, limit \\ 50, opts \\ []) do
    Entry
    |> followed_remote_notes(viewer_uri)
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_comment_preloads()
    |> Repo.all()
  end

  def get_recent_notes_for_person_feed(%Person{} = person, limit \\ 50, opts \\ []) do
    Entry
    |> local_comments()
    |> where([e], e.author_uri == ^person.uri)
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_comment_preloads()
    |> Repo.all()
  end
end
