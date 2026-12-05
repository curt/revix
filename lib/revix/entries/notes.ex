defmodule Revix.Entries.Notes do
  @moduledoc """
  Notes: replies to checkins, posts, and other notes. Creating and editing
  them, and the queries for conversations and feeds.
  """
  import Ecto.Query
  alias Revix.Repo
  alias Revix.Entries.Entry
  alias Revix.People.Person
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
    id = Revix.Ecto.Base58Id.autogenerate()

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

  def note_max_length(%{role: :owner}), do: nil

  def note_max_length(_scope),
    do: Application.get_env(:revix, :entry)[:comment_max_length] || 2000

  def get_conversation(%Entry{uri: checkin_uri, context: context_uri}) do
    Repo.all(
      from e in Entry,
        where:
          e.type == :note and
            (e.context == ^context_uri or e.context == ^checkin_uri or
               e.in_reply_to_uri == ^checkin_uri),
        order_by: [asc: e.published_at_utc],
        preload: [:author, in_reply_to: :author, entry_images: ^ordered_entry_images_query()]
    )
  end

  @doc """
  Walks up from `note` to the checkin or post its conversation hangs off.

  Returns `{:ok, root, ancestors}`, where `ancestors` are the notes between the
  root and `note`, oldest first. Federated notes can form cycles or very long
  chains, so the walk gives up with `{:error, :not_found}` after `max_depth`
  lookups, as it does when a parent is missing.
  """
  def ancestor_chain(%Entry{in_reply_to_uri: parent_uri}, max_depth \\ 50) do
    walk_to_root(parent_uri, max_depth, [])
  end

  defp walk_to_root(nil, _hops_left, _ancestors), do: {:error, :not_found}
  defp walk_to_root(_uri, 0, _ancestors), do: {:error, :not_found}

  defp walk_to_root(uri, hops_left, ancestors) do
    Entry
    |> where([e], e.uri == ^uri)
    |> Repo.one()
    |> root_or_parent(hops_left - 1, ancestors)
  end

  defp root_or_parent(%Entry{type: type} = root, _hops_left, ancestors)
       when type in [:checkin, :post] do
    root = Repo.preload(root, [:author, :place])
    {:ok, root, preload_for_display(ancestors)}
  end

  defp root_or_parent(%Entry{in_reply_to_uri: parent_uri} = note, hops_left, ancestors),
    do: walk_to_root(parent_uri, hops_left, [note | ancestors])

  defp root_or_parent(nil, _hops_left, _ancestors), do: {:error, :not_found}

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
    broadcast_context(updated.context, {:note_updated, updated})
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
