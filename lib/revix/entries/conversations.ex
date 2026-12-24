defmodule Revix.Entries.Conversations do
  @moduledoc """
  The conversation a note sits in: walking up to its root checkin or post,
  loading every note below a root, and addressing and broadcasting replies
  as that conversation does.
  """
  import Ecto.Query
  import Revix.Entries.Query
  import Revix.Entries.Events

  alias Revix.ActivityPub.TagUri
  alias Revix.Entries.Entry
  alias Revix.Federation
  alias Revix.Repo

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

  @doc """
  Every note below `root`, at any depth, found by what each replies to alone:
  one that only shares the root's `context` may belong to another entry.
  """
  def notes_below(%Entry{uri: root_uri}) do
    notes = from e in Entry, where: e.type == :note
    direct = from e in notes, where: e.in_reply_to_uri == ^root_uri, select: %{uri: e.uri}

    deeper =
      from e in notes,
        join: parent in "below",
        on: e.in_reply_to_uri == parent.uri,
        select: %{uri: e.uri}

    Entry
    |> recursive_ctes(true)
    |> with_cte("below", as: ^union_all(direct, ^deeper))
    |> join(:inner, [e], below in "below", on: below.uri == e.uri)
    |> Repo.all()
  end

  @doc """
  What `Events.enqueue_withdrawal/1` needs to retract each local one of `notes`,
  all below `root`, once their rows are gone: `{note, remote_parent}`, the note
  addressed as when it was sent. Empty when `root` never leaves this site.
  """
  def withdrawals(_notes, %Entry{visibility: visibility})
      when visibility in [:private, :instance],
      do: []

  def withdrawals(notes, %Entry{} = root) do
    for %Entry{origin: :local, tombstoned_at: nil} = note <- notes,
        do: {address_by_root({:ok, root, []}, note), remote_parent(note)}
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
  `entry` as its conversation addresses it: a reply takes its root checkin or
  post's visibility and, under a non-public root, goes to the root author's
  followers (`:audience_author`). One too deep to know its root is private.
  Other entries, and replies whose root is gone, come back as they are.
  """
  def addressed_as_conversation(%Entry{type: :note} = note),
    do: note |> ancestor_chain() |> address_by_root(note)

  def addressed_as_conversation(%Entry{} = entry), do: entry

  # Replies are stored public, so a public root leaves them as they are.
  defp address_by_root({:ok, %Entry{visibility: :public}, _ancestors}, note), do: note

  defp address_by_root({:ok, %Entry{} = root, _ancestors}, note),
    do: %{note | visibility: root.visibility, audience_author: Repo.preload(root, :author).author}

  defp address_by_root({:error, :too_deep}, note), do: %{note | visibility: :private}
  defp address_by_root(_no_root, note), do: note

  @doc """
  Whether `entry` is a draft, or a note in the conversation of a draft, even
  one since deleted.
  """
  def under_draft?(%Entry{} = entry), do: entry |> ancestor_chain() |> draft_root?()

  defp draft_root?({:ok, root, _ancestors}), do: Entry.draft?(root)
  defp draft_root?({:error, reason}), do: reason == :draft_deleted

  @doc """
  The note whose `context` tells the thread of a broken chain of notes, given
  topmost first: the first local one, since another server can claim any
  context, or else the top one.
  """
  def thread_witness([top | _] = chain), do: Enum.find(chain, top, &(&1.origin == :local))

  @doc """
  The local checkins and posts filed under any of `contexts`, by context. One's
  thread is its `context`, or its own URI for those from before May 2026.
  """
  def thread_roots([]), do: %{}

  def thread_roots(contexts) do
    from(e in Entry,
      where: e.origin == :local and e.type in [:checkin, :post],
      where: e.context in ^contexts or e.uri in ^contexts
    )
    |> Repo.all()
    |> Enum.flat_map(&[{&1.context, &1}, {&1.uri, &1}])
    |> Map.new()
    |> Map.take(contexts)
  end

  @doc """
  The root of a chain broken by a missing local parent, from its
  `thread_witness/1` and the `thread_roots/1` of that note's context. The
  parent was either a draft or a comment, which until August 2026 were deleted
  outright too. So this is the thread's root when stored, `nil` when a local
  note's thread belongs to another server, and otherwise `:deleted_draft`, the
  safer guess when the context says nothing.
  """
  def lost_root(%Entry{context: context} = witness, roots),
    do: Map.get_lazy(roots, context, fn -> unstored_root(witness) end)

  defp unstored_root(%Entry{origin: :local, context: context}) when is_binary(context),
    do: if(local_thread?(context), do: :deleted_draft)

  defp unstored_root(_witness), do: :deleted_draft

  defp local_thread?(context), do: TagUri.local?(context) or Federation.local_url?(context)

  @doc """
  Walks up from `note` to the checkin or post its conversation hangs off.

  Returns `{:ok, root, ancestors}`, where `ancestors` are the notes between the
  root and `note`, oldest first. A remote note with no stored parent (a
  top-level remote note, or one whose parent was never fetched) is the root of
  its own conversation. Federated notes can form cycles or very long chains, so
  the walk gives up with `{:error, :too_deep}` after `max_depth` lookups: the
  root may not be public, so treat the note as hidden. It is
  `{:error, :not_found}` when a local note's parent is missing. When a parent missing from this
  site breaks the chain, `lost_root/2` picks the root; below a deleted draft
  that is `{:error, :draft_deleted}`.
  """
  def ancestor_chain(entry, max_depth \\ @max_depth)

  def ancestor_chain(%Entry{type: type} = root, _max_depth) when type in [:checkin, :post],
    do: {:ok, Repo.preload(root, [:author, :place]), []}

  def ancestor_chain(%Entry{in_reply_to_uri: parent_uri} = note, max_depth) do
    parent_uri |> walk_to_root(max_depth, [], note) |> root_or_thread(note)
  end

  defp root_or_thread({:broken, below, ancestors}, note) do
    witness = thread_witness(ancestors ++ [note])

    witness.context
    |> List.wrap()
    |> thread_roots()
    |> then(&lost_root(witness, &1))
    |> thread_root(below, ancestors)
  end

  defp root_or_thread(found, _note), do: found

  defp thread_root(%Entry{} = root, _below, ancestors),
    do: {:ok, Repo.preload(root, [:author, :place]), preload_for_display(ancestors)}

  defp thread_root(nil, below, ancestors), do: top_note_root(below, ancestors)
  defp thread_root(:deleted_draft, _below, _ancestors), do: {:error, :draft_deleted}

  # `below` is the note whose parent is being looked up.
  defp walk_to_root(nil, _hops_left, ancestors, below), do: top_note_root(below, ancestors)
  defp walk_to_root(_uri, 0, _ancestors, _below), do: {:error, :too_deep}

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

  defp root_or_parent(nil, _hops_left, ancestors, below),
    do: below.in_reply_to_uri |> Federation.local_url?() |> missing_parent(below, ancestors)

  defp missing_parent(true, below, ancestors), do: {:broken, below, ancestors}
  defp missing_parent(false, below, ancestors), do: top_note_root(below, ancestors)

  defp top_note_root(%Entry{origin: :remote, type: :note} = top, ancestors) do
    root = Repo.preload(top, [:author, :place])
    {:ok, root, preload_for_display(List.delete(ancestors, top))}
  end

  defp top_note_root(_below, _ancestors), do: {:error, :not_found}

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
  defp root_context({:error, _reason}), do: []

  @doc """
  Preloads what a note row shows: its author and its images, in order.
  """
  def preload_for_display(notes),
    do: Repo.preload(notes, [:author, entry_images: ordered_entry_images_query()])
end
