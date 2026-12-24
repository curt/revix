defmodule Revix.Entries do
  @moduledoc """
  Owns local check-ins and posts: reading, creating, editing, publishing, and
  deleting them, with their broadcasts and delivery. Replies live in
  `Entries.Notes`; entries received over ActivityPub in `Entries.Inbound`.
  """

  import Ecto.Query
  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.People.Person
  alias Revix.People.Scope
  alias Revix.Places.Place
  alias Revix.Repo
  import Revix.Entries.Query
  import Revix.Entries.Events

  def get_local_checkins(opts \\ []) do
    Entry
    |> local_checkins()
    |> published_checkins()
    |> audience(Keyword.get(opts, :scope))
    |> order_by_recency()
    |> with_checkin_preloads()
    |> Repo.all()
  end

  @doc """
  Counts local published public check-ins and posts (the "post-like" entry
  types), excluding drafts and tombstoned entries. Used for the NodeInfo
  `usage.localPosts` figure.
  """
  def count_local_published_entries do
    Entry
    |> where(
      [e],
      e.origin == :local and e.type in [:checkin, :post] and e.visibility == :public and
        not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at)
    )
    |> Repo.aggregate(:count)
  end

  def get_recent_checkins(limit \\ 50, opts \\ []) do
    Entry
    |> local_checkins()
    |> published_checkins()
    |> audience(Keyword.get(opts, :scope))
    |> maybe_before_recency(Keyword.get(opts, :before))
    |> order_by_recency()
    |> maybe_limit(limit)
    |> with_checkin_preloads()
    |> Repo.all()
  end

  def get_recent_checkins_for_person(%Person{} = person, limit \\ 50, opts \\ []) do
    Entry
    |> local_checkins()
    |> published_checkins()
    |> where([e], e.author_uri == ^person.uri)
    |> audience(Keyword.get(opts, :scope))
    |> maybe_before_recency(Keyword.get(opts, :before))
    |> order_by_recency()
    |> maybe_limit(limit)
    |> with_checkin_preloads()
    |> Repo.all()
  end

  @doc """
  Published checkins with `tag`, most recent first. Remote ones are included
  only for a `:viewer_uri` who follows their author.
  """
  def get_recent_checkins_for_tag(%Revix.Tags.Tag{} = tag, limit \\ 50, opts \\ []) do
    Entry
    |> tagged(tag)
    |> where([e], e.type == :checkin)
    |> visible_to(Keyword.get(opts, :viewer_uri))
    |> audience(Keyword.get(opts, :scope))
    |> published_checkins()
    |> maybe_before_recency(Keyword.get(opts, :before))
    |> order_by_recency()
    |> maybe_limit(limit)
    |> with_checkin_preloads()
    |> Repo.all()
  end

  @doc """
  Published posts with `tag`, most recent first. Remote notes that aren't
  replies count as posts: that's how other servers' posts arrive. Remote ones
  are included only for a `:viewer_uri` who follows their author.
  """
  def get_recent_posts_for_tag(%Revix.Tags.Tag{} = tag, limit \\ 50, opts \\ []) do
    Entry
    |> tagged(tag)
    |> where([e], e.type == :post or (e.type == :note and is_nil(e.in_reply_to_uri)))
    |> visible_to(Keyword.get(opts, :viewer_uri))
    |> audience(Keyword.get(opts, :scope))
    |> published_posts()
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_post_preloads()
    |> Repo.all()
  end

  defp tagged(query, %Revix.Tags.Tag{id: tag_id}) do
    join(query, :inner, [e], et in Revix.Tags.EntryTag,
      on: et.entry_id == e.id and et.tag_id == ^tag_id
    )
  end

  def get_local_posts_for_place(%Place{} = place, opts \\ []) do
    Entry
    |> local_posts()
    |> published_posts()
    |> audience(Keyword.get(opts, :scope))
    |> join(:inner, [e], ep in EntryPlace, on: ep.entry_uri == e.uri)
    |> where([e, ep], ep.place_uri == ^place.uri)
    |> order_by_published()
    |> with_post_preloads()
    |> Repo.all()
  end

  def get_local_checkins_for_place(%Place{} = place, opts \\ []) do
    Entry
    |> local_checkins()
    |> published_checkins()
    |> audience(Keyword.get(opts, :scope))
    |> where([e], e.place_uri == ^place.uri)
    |> order_by_recency()
    |> with_checkin_preloads()
    |> Repo.all()
  end

  def get_local_checkin(id, scope \\ nil),
    do: id |> local_checkin_by_id() |> entry_visible_or_not_found(scope)

  @doc "Any local checkin, whoever may see it: for owner-only maintenance."
  def get_any_local_checkin(id), do: id |> local_checkin_by_id() |> entry_ok_or_not_found()

  defp local_checkin_by_id(id) do
    Entry
    |> local_checkins()
    |> where([e], e.id == ^id)
    |> with_checkin_preloads()
    |> Repo.one()
  rescue
    Ecto.Query.CastError -> nil
  end

  def change_checkin(role, attrs \\ %{}) do
    Entry.checkin_changeset(%Entry{}, attrs, role)
  end

  def change_checkin_for_update(%Entry{} = entry, role \\ :user) do
    Entry.update_checkin_changeset(entry, %{}, role)
  end

  def change_checkin_for_update(%Entry{} = entry, attrs, role) do
    Entry.update_checkin_changeset(entry, attrs, role)
  end

  def update_local_checkin(%Entry{} = entry, attrs, role \\ :user, opts \\ []) do
    entry
    |> Entry.update_checkin_changeset(attrs, role)
    |> Repo.update()
    |> maybe_enqueue_delivery("Update", opts)
  end

  def create_local_checkin(scope, %Place{} = place, attrs, uri_fn, url_fn, opts \\ []) do
    mode = Keyword.get(opts, :mode, :publish)
    result = insert_local_checkin(scope, place, attrs, uri_fn, url_fn, mode)

    if mode == :publish do
      result
      |> tap_ok(&broadcast_feed({:checkin_created, &1}))
      |> maybe_enqueue_delivery("Create", opts)
    else
      result
    end
  end

  defp insert_local_checkin(scope, place, attrs, uri_fn, url_fn, mode) do
    id = Base58Id.autogenerate()

    entry = %Entry{
      id: id,
      type: :checkin,
      origin: :local,
      uri: uri_fn.(id),
      url: url_fn.(id, place.slug),
      author_uri: scope.person.uri,
      place_uri: place.uri
    }

    changeset =
      case mode do
        :draft -> Entry.draft_checkin_changeset(entry, attrs, scope.role)
        :publish -> Entry.checkin_changeset(entry, attrs, scope.role)
      end

    Repo.insert(changeset)
  end

  @doc """
  Creates a local checkin and, within the same transaction, inserts EntryPerson
  records for each URI in `companion_uris`.

  Each person is stored once and the author never is
  (`Revix.EntryPeople.companion_uris/2`).
  """
  def create_local_checkin_with_companions(
        scope,
        place,
        attrs,
        uri_fn,
        url_fn,
        companion_uris,
        opts \\ []
      ) do
    Repo.transact(fn ->
      with {:ok, checkin} <- create_local_checkin(scope, place, attrs, uri_fn, url_fn, opts) do
        {:ok, {checkin, insert_companions!(checkin, companion_uris)}}
      end
    end)
    |> notify_companions()
  end

  @doc """
  Saves a new local checkin at `place`, the one path for the web form and the
  app API. One transaction inserts the checkin, its companions, and whatever
  `:attach` adds; after it commits, `:after_commit` runs, then a published
  checkin is broadcast and its Create delivered, so the Create carries what
  both hooks added, and its companions are notified. Opts:

    * `:mode` — `:draft` (default) or `:publish`
    * `:companion_uris` — default `[]`
    * `:attach` — `fn checkin -> {:ok, _} | {:error, reason}`, database
      writes only; an error undoes the whole save
    * `:after_commit` — `fn checkin -> result`, for slow work such as
      storing uploads

  Returns `{:ok, checkin, after_commit_result}` or `{:error, changeset | reason}`.
  """
  def save_new_checkin(scope, place, attrs, uri_fn, url_fn, opts \\ []) do
    mode = Keyword.get(opts, :mode, :draft)

    fn ->
      with {:ok, checkin} <- insert_local_checkin(scope, place, attrs, uri_fn, url_fn, mode) do
        save_new_links(checkin, [], opts)
      end
    end
    |> Repo.transact()
    |> saved_new(mode, opts)
  end

  def get_recent_posts(limit \\ 50, opts \\ []) do
    Entry
    |> local_posts()
    |> published_posts()
    |> audience(Keyword.get(opts, :scope))
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_post_preloads()
    |> Repo.all()
  end

  def get_recent_posts_for_person(%Person{} = person, limit \\ 50, opts \\ []) do
    Entry
    |> local_posts()
    |> published_posts()
    |> where([e], e.author_uri == ^person.uri)
    |> audience(Keyword.get(opts, :scope))
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(limit)
    |> with_post_preloads()
    |> Repo.all()
  end

  def get_draft_checkins_for_person(%Person{} = person, opts \\ []) do
    Entry
    |> local_checkins()
    |> draft_posts()
    |> where([e], e.author_uri == ^person.uri)
    |> order_by([e], desc: e.updated_at)
    |> maybe_limit(Keyword.get(opts, :limit, 50))
    |> with_checkin_preloads()
    |> Repo.all()
  end

  def get_draft_posts_for_person(%Person{} = person, opts \\ []) do
    Entry
    |> local_posts()
    |> draft_posts()
    |> where([e], e.author_uri == ^person.uri)
    |> order_by([e], desc: e.updated_at)
    |> maybe_limit(Keyword.get(opts, :limit, 50))
    |> with_post_preloads()
    |> Repo.all()
  end

  def get_local_post(id, scope \\ nil),
    do: id |> local_post_by_id() |> entry_visible_or_not_found(scope)

  @doc "Any local post, whoever may see it: for owner-only maintenance."
  def get_any_local_post(id), do: id |> local_post_by_id() |> entry_ok_or_not_found()

  defp local_post_by_id(id) do
    Entry
    |> local_posts()
    |> where([e], e.id == ^id)
    |> with_post_preloads()
    |> Repo.one()
  rescue
    Ecto.Query.CastError -> nil
  end

  def change_post(attrs \\ %{}) do
    Entry.draft_post_changeset(%Entry{}, attrs)
  end

  def change_post_for_update(%Entry{} = entry, role \\ :user) do
    Entry.update_post_changeset(entry, %{}, role)
  end

  def change_post_for_update(%Entry{} = entry, attrs, role) do
    Entry.update_post_changeset(entry, attrs, role)
  end

  def change_post_for_draft_update(%Entry{} = entry, attrs \\ %{}) do
    Entry.draft_post_changeset(entry, attrs)
  end

  def update_draft_post(%Entry{} = entry, attrs) do
    entry
    |> Entry.draft_post_changeset(attrs)
    |> Repo.update()
  end

  def update_local_post(%Entry{} = entry, attrs, role, url_fn, opts \\ []) do
    entry
    |> Entry.update_post_changeset(attrs, role)
    |> put_post_url(url_fn)
    |> Repo.update()
    |> maybe_enqueue_delivery("Update", opts)
  end

  def create_local_post(scope, attrs, uri_fn, url_fn, opts \\ []) do
    mode = Keyword.get(opts, :mode, :publish)

    scope
    |> insert_local_post(attrs, uri_fn, url_fn, mode)
    |> maybe_enqueue_post_delivery(mode, opts)
  end

  defp insert_local_post(scope, attrs, uri_fn, url_fn, mode) do
    id = Base58Id.autogenerate()

    %Entry{id: id, type: :post, origin: :local, uri: uri_fn.(id), author_uri: scope.person.uri}
    |> build_create_post_changeset(attrs, mode)
    |> put_post_url(url_fn)
    |> Repo.insert()
  end

  defp build_create_post_changeset(entry, attrs, :draft),
    do: Entry.draft_post_changeset(entry, attrs)

  defp build_create_post_changeset(entry, attrs, :publish),
    do: Entry.publish_post_changeset(entry, attrs)

  defp maybe_enqueue_post_delivery({:ok, post} = result, :publish, opts) do
    broadcast_feed({:post_created, post})
    maybe_deliver(post, "Create", opts)
    result
  end

  defp maybe_enqueue_post_delivery(result, _mode, _opts), do: result

  def publish_local_post(%Entry{} = entry, attrs, url_fn, opts \\ []) do
    entry
    |> publish_post_changeset(attrs, url_fn)
    |> Repo.update()
    |> tap_ok(&broadcast_feed({:post_created, &1}))
    |> maybe_enqueue_delivery("Create", opts)
  end

  @doc """
  Publishes a draft post as stored now, whatever `entry` held when loaded,
  and delivers it. Errors: `:not_found` (deleted), `:not_draft` (published
  meanwhile), or a changeset (no valid `published_tz`).
  """
  def publish_draft_post(%Entry{id: id}, attrs, url_fn) do
    Entry
    |> local_posts()
    |> update_draft(id, &publish_post_changeset(&1, attrs, url_fn))
    |> tap_ok(&broadcast_feed({:post_created, &1}))
    |> tap_ok(&enqueue_deliver_entry(&1, "Create"))
  end

  defp publish_post_changeset(entry, attrs, url_fn) do
    entry
    |> Entry.publish_draft_post_changeset(attrs)
    |> put_post_url(url_fn)
  end

  # A post's URL slugs its date and name, so it follows the changeset.
  defp put_post_url(changeset, url_fn) do
    url =
      url_fn.(%{
        id: Ecto.Changeset.get_field(changeset, :id),
        published_at_local: Ecto.Changeset.get_field(changeset, :published_at_local),
        name: Ecto.Changeset.get_field(changeset, :name)
      })

    Ecto.Changeset.put_change(changeset, :url, url)
  end

  @doc """
  Saves a new local post, with `:place_uris` (default `[]`) besides the
  opts of `save_new_checkin/6`.
  """
  def save_new_post(scope, attrs, uri_fn, url_fn, opts \\ []) do
    mode = Keyword.get(opts, :mode, :draft)

    fn ->
      with {:ok, post} <- insert_local_post(scope, attrs, uri_fn, url_fn, mode) do
        save_new_links(post, Keyword.get(opts, :place_uris, []), opts)
      end
    end
    |> Repo.transact()
    |> saved_new(mode, opts)
  end

  defp save_new_links(entry, place_uris, opts) do
    insert_companions!(entry, Keyword.get(opts, :companion_uris, []))
    Enum.each(place_uris, &insert_entry_place!(entry, &1))

    with {:ok, _attached} <- Keyword.get(opts, :attach, &{:ok, &1}).(entry) do
      {:ok, entry}
    end
  end

  # Publishing notifies the companions too (`maybe_notify_subscribers/2`).
  defp saved_new({:ok, entry}, mode, opts) do
    after_commit = Keyword.get(opts, :after_commit, fn _entry -> nil end).(entry)
    announce_new(mode, entry)
    {:ok, entry, after_commit}
  end

  defp saved_new(error, _mode, _opts), do: error

  defp announce_new(:publish, %Entry{type: type} = entry) do
    broadcast_feed({created_event(type), entry})
    enqueue_deliver_entry(entry, "Create")
  end

  defp announce_new(:draft, _entry), do: :ok

  defp created_event(:checkin), do: :checkin_created
  defp created_event(:post), do: :post_created

  defp insert_entry_place!(entry, place_uri) do
    %EntryPlace{}
    |> EntryPlace.create_changeset(%{
      entry_uri: entry.uri,
      place_uri: place_uri
    })
    |> Repo.insert!()
  end

  defp insert_companions!(entry, companion_uris) do
    entry.author_uri
    |> Revix.EntryPeople.companion_uris(companion_uris)
    |> Enum.map(fn person_uri ->
      %EntryPerson{}
      |> EntryPerson.create_changeset(%{
        entry_uri: entry.uri,
        person_uri: person_uri,
        type: :companion,
        origin: :local
      })
      |> Repo.insert!()
    end)
  end

  # Runs after the transaction commits, as tagging on edit does
  # (EntryPeople.add_companion/3). The notifier skips drafts; publishing
  # notifies their companions then.
  defp notify_companions({:ok, {entry, companions}}) do
    Enum.each(companions, fn ep -> notifications().notify_companion_tag(ep) end)
    {:ok, entry}
  end

  defp notify_companions({:error, _reason} = error), do: error

  def get_entry_by_uri(uri) do
    Entry
    |> where([e], e.uri == ^uri)
    |> Repo.one()
    |> entry_ok_or_not_found()
  end

  def get_entry_by_uri_with_place(uri) do
    Entry
    |> where([e], e.uri == ^uri)
    |> preload([:place])
    |> Repo.one()
    |> entry_ok_or_not_found()
  end

  def get_entry_context_uri(object_uri) do
    case Repo.get_by(Entry, uri: object_uri) do
      %Entry{context: context} when is_binary(context) -> context
      %Entry{uri: uri} -> uri
      nil -> nil
    end
  end

  def subscribe_to_context(context_uri) do
    Phoenix.PubSub.subscribe(Revix.PubSub, "context:#{context_uri}")
  end

  @doc """
  A draft is visible only to its author; others get `{:error, :not_found}` so
  its existence isn't revealed. Says nothing of visibility: pair it with
  `can_view?/2`.
  """
  def authorize_view(%Entry{published_at_utc: %DateTime{}}, _scope), do: :ok

  def authorize_view(%Entry{author_uri: uri}, %{person: %{uri: uri}}), do: :ok

  def authorize_view(%Entry{}, _scope), do: {:error, :not_found}

  def get_entry(id) do
    Entry
    |> where([e], e.id == ^id)
    |> Repo.one()
    |> entry_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  def publish_local_checkin(%Entry{} = entry, opts \\ []) do
    entry
    |> Entry.publish_checkin_changeset()
    |> Repo.update()
    |> tap_ok(&broadcast_feed({:checkin_created, &1}))
    |> maybe_enqueue_delivery("Create", opts)
  end

  @doc """
  Publishes a draft checkin as stored now, whatever `entry` held when loaded,
  and delivers it. Errors: `:not_found` (deleted), `:not_draft` (published
  meanwhile).
  """
  def publish_draft_checkin(%Entry{id: id}) do
    Entry
    |> local_checkins()
    |> with_checkin_preloads()
    |> update_draft(id, &Entry.publish_checkin_changeset/1)
    |> tap_ok(&broadcast_feed({:checkin_created, &1}))
    |> tap_ok(&enqueue_deliver_entry(&1, "Create"))
  end

  @doc "Holds `entry`'s row until the transaction ends."
  def lock_entry(%Entry{id: id}),
    do: Repo.one(from e in Entry, where: e.id == ^id, select: e.id, lock: "FOR UPDATE")

  # Reads the row under lock, so two callers can't both publish one draft and
  # neither publishes what it held before a concurrent edit.
  defp update_draft(query, id, build_changeset) do
    Repo.transact(fn ->
      query
      |> where([e], e.id == ^id)
      |> lock("FOR UPDATE")
      |> Repo.one()
      |> update_locked_draft(build_changeset)
    end)
  end

  defp update_locked_draft(nil, _build), do: {:error, :not_found}

  defp update_locked_draft(%Entry{published_at_utc: %DateTime{}}, _build),
    do: {:error, :not_draft}

  defp update_locked_draft(draft, build),
    do: draft |> build.() |> Repo.update()

  @doc """
  Deletes an entry outright. A draft takes every comment below it along, and
  other servers are told to drop the local ones, which they may have been sent
  before drafts refused comments; a published entry's comments stay. Errors:
  `:not_found` (already deleted), `:not_draft` (published since loaded).
  """
  def delete_entry(%Entry{} = entry) do
    with {:ok, {deleted, comments, withdrawals, image_ids}} <-
           Repo.transact(fn -> delete_locked(entry) end) do
      # After commit, so a file failure can't undo the deletion.
      Revix.Media.delete_orphaned_images(image_ids)
      if deleted.published_at_utc, do: enqueue_deliver_entry(deleted, "Delete")
      withdraw_comments(comments, withdrawals)
      {:ok, deleted}
    end
  end

  # Under lock, so a draft published meanwhile keeps its row and comments.
  defp delete_locked(%Entry{id: id} = entry) do
    Entry
    |> where([e], e.id == ^id)
    |> lock("FOR UPDATE")
    |> Repo.one()
    |> delete_unless_published(Entry.draft?(entry), entry)
  end

  defp delete_unless_published(nil, _draft?, _entry), do: {:error, :not_found}

  defp delete_unless_published(%Entry{published_at_utc: %DateTime{}}, true, _entry),
    do: {:error, :not_draft}

  defp delete_unless_published(stored, draft?, entry) do
    comments = if draft?, do: Conversations.notes_below(entry), else: []
    # Read first: the links these need go with the rows.
    withdrawals = Conversations.withdrawals(comments, stored)
    image_ids = image_ids([entry | comments])

    with {:ok, deleted} <- delete_entry_rows(entry, comments),
         do: {:ok, {deleted, comments, withdrawals, image_ids}}
  end

  defp image_ids(entries) do
    for %{id: id} <- entries, image <- Revix.Media.get_images_for_entry(id), do: image.id
  end

  # Rows that point at an entry by URI, which no foreign key cascades.
  defp delete_entry_rows(entry, comments) do
    uris = Enum.map([entry | comments], & &1.uri)
    comment_ids = Enum.map(comments, & &1.id)

    Repo.delete_all(from ep in EntryPerson, where: ep.entry_uri in ^uris)
    Repo.delete_all(from ep in EntryPlace, where: ep.entry_uri in ^uris)
    Repo.delete_all(from l in Revix.Likes.Like, where: l.object_uri in ^uris)
    Repo.delete_all(from e in Entry, where: e.id in ^comment_ids)
    Repo.delete(entry)
  end

  defp withdraw_comments([], _withdrawals), do: :ok

  defp withdraw_comments(comments, withdrawals) do
    notifications().retract_entry_notifications(Enum.map(comments, & &1.uri))
    Enum.each(withdrawals, &enqueue_withdrawal/1)
  end

  def tombstone_entry(%Entry{type: :note} = entry), do: do_tombstone_entry(entry)

  def tombstone_entry(%Entry{published_at_utc: nil}), do: {:error, :not_published}

  def tombstone_entry(%Entry{} = entry), do: do_tombstone_entry(entry)

  defp do_tombstone_entry(%Entry{} = entry) do
    result =
      entry
      |> Entry.tombstone_changeset()
      |> Repo.update()

    with {:ok, tombstoned} <- result do
      detach_all_images(tombstoned)
      Conversations.broadcast_to_conversation(tombstoned, {:note_tombstoned, tombstoned.id})
      enqueue_deliver_entry(tombstoned, "Delete")
      {:ok, tombstoned}
    end
  end

  # Detaches every image from the entry; Media deletes any image no other
  # entry still uses, file included.
  defp detach_all_images(%Entry{id: id}) do
    id
    |> Revix.Media.get_images_for_entry()
    |> Enum.each(&Revix.Media.remove_image_from_entry(id, &1.id))
  end

  def subscribe_to_feed do
    Phoenix.PubSub.subscribe(Revix.PubSub, "feed")
  end

  @doc """
  Returns whether `entry` is visible to `scope` (`nil` means an anonymous
  visitor). See `visible_entries/2`.
  """
  def can_view?(%Entry{} = entry, scope), do: visible_entries([entry], scope) != []

  @doc """
  The entries `scope` may see, in their order:

  - `:public` — everyone
  - `:instance` — anyone signed in here
  - `:followers` — the author's accepted followers
  - `:private` — nobody else

  The author and the entry's companions always see it, but a draft shows to
  its author alone. At most one follow and one companion query, whatever the
  list's length.
  """
  def visible_entries(entries, scope) do
    entries
    |> Enum.reject(&(Entry.draft?(&1) and not scope_author?(scope, &1)))
    |> in_audience(scope)
  end

  defp in_audience(entries, nil), do: Enum.filter(entries, &(&1.visibility == :public))

  defp in_audience(entries, %Scope{person: %{uri: viewer}}) do
    gated = Enum.reject(entries, &open_to?(&1, viewer))

    followed =
      Revix.Follows.followed_among(
        viewer,
        for(%{visibility: :followers, author_uri: uri} <- gated, uniq: true, do: uri)
      )

    with_viewer = Revix.EntryPeople.companion_entry_uris(viewer, Enum.map(gated, & &1.uri))

    Enum.filter(
      entries,
      &(open_to?(&1, viewer) or MapSet.member?(with_viewer, &1.uri) or
          followed_by?(&1, followed))
    )
  end

  defp open_to?(%Entry{visibility: visibility}, _viewer) when visibility in [:public, :instance],
    do: true

  defp open_to?(%Entry{author_uri: viewer}, viewer), do: true
  defp open_to?(_entry, _viewer), do: false

  defp followed_by?(%Entry{visibility: :followers, author_uri: uri}, followed),
    do: MapSet.member?(followed, uri)

  defp followed_by?(_entry, _followed), do: false

  defp entry_visible_or_not_found(%Entry{} = entry, scope),
    do: found_if(can_view?(entry, scope) and viewable_state?(entry, scope), entry)

  defp entry_visible_or_not_found(nil, _scope), do: {:error, :not_found}

  defp scope_author?(%Scope{person: %{uri: uri}}, %Entry{author_uri: author_uri}),
    do: uri == author_uri

  defp scope_author?(_scope, _entry), do: false

  defp viewable_state?(%Entry{published_at_utc: %DateTime{}}, _scope), do: true
  defp viewable_state?(entry, scope), do: scope_author?(scope, entry)

  defp found_if(true, entry), do: {:ok, entry}
  defp found_if(false, _entry), do: {:error, :not_found}

  def enqueue_delivery(%Entry{} = entry, type), do: enqueue_deliver_entry(entry, type)

  defp maybe_enqueue_delivery({:ok, entry} = result, type, opts) do
    maybe_deliver(entry, type, opts)
    result
  end

  defp maybe_enqueue_delivery(result, _type, _opts), do: result

  # Callers that attach images first pass `enqueue_delivery: false`.
  defp maybe_deliver(entry, type, opts) do
    if Keyword.get(opts, :enqueue_delivery, true), do: enqueue_deliver_entry(entry, type)
  end
end
