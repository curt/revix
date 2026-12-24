defmodule Revix.Entries.Notes do
  @moduledoc """
  Notes, the replies to checkins, posts and other notes: creating, editing
  and reading them. The conversation a note sits in is `Entries.Conversations`.
  """
  import Ecto.Query
  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Conversations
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

  Under an unpublished draft it returns `{:error, :not_published}`: replies are
  delivered at once, which would reveal the draft.
  """
  def create_reply(scope, parent, attrs, uri_fn, url_fn, opts \\ []) do
    parent
    |> Conversations.under_draft?()
    |> create_unless_draft(scope, parent, attrs, {uri_fn, url_fn}, opts)
  end

  defp create_unless_draft(true, _scope, _parent, _attrs, _uri_fns, _opts),
    do: {:error, :not_published}

  defp create_unless_draft(false, scope, parent, attrs, uri_fns, opts) do
    context_uri =
      Keyword.get_lazy(opts, :context, fn -> parent.context || parent.in_reply_to_uri end)

    create_local_note(scope, parent.uri, context_uri, attrs, uri_fns, opts)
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
    Conversations.broadcast_to_conversation(updated, {:note_updated, updated})
    enqueue_deliver_entry(updated, "Update")
    {:ok, updated}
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
