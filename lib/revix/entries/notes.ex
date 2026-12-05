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

  def create_comment(scope, checkin, attrs, uri_fn, url_fn, opts \\ []) do
    create_local_note(scope, checkin.uri, checkin.context, attrs, {uri_fn, url_fn}, opts)
  end

  @doc """
  Creates a local reply to `parent_comment`. The reply joins the parent's thread
  unless `:context` names the thread to put it in, as the comment section does
  so a reply always shows on the page it was written on.
  """
  def create_reply(scope, parent_comment, attrs, uri_fn, url_fn, opts \\ []) do
    context_uri =
      Keyword.get_lazy(opts, :context, fn ->
        parent_comment.context || parent_comment.in_reply_to_uri
      end)

    create_local_note(scope, parent_comment.uri, context_uri, attrs, {uri_fn, url_fn}, [])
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
  the person it replies to. `create_comment/6` does this itself unless it is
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
    include_replies = Keyword.get(opts, :include_replies, false)

    Entry
    |> local_comments()
    |> maybe_exclude_replies(include_replies)
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_comment_preloads()
    |> Repo.all()
  end

  def get_recent_notes_for_person_feed(%Person{} = person, limit \\ 50, opts \\ []) do
    include_replies = Keyword.get(opts, :include_replies, false)

    Entry
    |> local_comments()
    |> where([e], e.author_uri == ^person.uri)
    |> maybe_exclude_replies(include_replies)
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_comment_preloads()
    |> Repo.all()
  end

  defp maybe_exclude_replies(query, true), do: query

  defp maybe_exclude_replies(query, false) do
    join(query, :left, [e], parent in Entry, on: parent.uri == e.in_reply_to_uri)
    |> where([e, parent], is_nil(parent.id) or parent.type != :note)
  end
end
