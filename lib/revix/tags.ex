defmodule Revix.Tags do
  @moduledoc """
  Tags that belong to one author and label that author's entries and traces.

  Only owners and contributors may create local tags and attach them, and
  only to items they authored, using their own tags. Only a tag's author may
  edit or delete it. Deleting a tag removes its links; the entries and traces
  stay.

  Editing or deleting a tag changes how its published local entries federate,
  so those entries are re-delivered. Callers may pass `on_entries_changed:` to
  replace the re-delivery (tests do).
  """
  import Ecto.Query

  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.People.Scope
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Tags.{EntryTag, Tag, TraceTag}
  alias Revix.Traces.{Trace, Waypoint}

  @search_limit 10

  ## Reading

  def get_tag(id) do
    Tag |> Repo.get(id) |> tag_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  defp tag_ok_or_not_found(%Tag{} = tag), do: {:ok, tag}
  defp tag_ok_or_not_found(nil), do: {:error, :not_found}

  def list_tags_for_entry(%Entry{id: id}) do
    Repo.all(
      from t in Tag,
        join: et in EntryTag,
        on: et.tag_id == t.id,
        where: et.entry_id == ^id,
        order_by: ^by_name()
    )
  end

  def list_tags_for_trace(%Trace{id: id}) do
    Repo.all(
      from t in Tag,
        join: tt in TraceTag,
        on: tt.tag_id == t.id,
        where: tt.trace_id == ^id,
        order_by: ^by_name()
    )
  end

  @doc "The scope's own tags whose name or slug contains `query`, by name."
  def search_own_tags(%Scope{person: %{uri: author_uri}}, query) when is_binary(query),
    do: query |> String.trim() |> search_own(author_uri)

  defp search_own("", _author_uri), do: []

  # The hashtag pattern is the query's own key, so "Coffee W" finds "coffeewalks".
  defp search_own(query, author_uri) do
    pattern = like_pattern(query)
    hashtag_pattern = like_pattern(Tag.hashtag_key(query) || query)

    Repo.all(
      from t in Tag,
        where: t.author_uri == ^author_uri,
        where:
          ilike(t.name, ^pattern) or ilike(t.slug, ^pattern) or
            ilike(t.hashtag, ^hashtag_pattern),
        order_by: ^by_name(),
        limit: @search_limit
    )
  end

  defp like_pattern(text), do: "%" <> escape_like(text) <> "%"

  defp escape_like(text), do: String.replace(text, ~r/[\\%_]/, "\\\\\\0")

  defp by_name, do: [asc: dynamic([t], fragment("lower(?)", t.name)), asc: :id]

  ## The tag page

  @doc "Traces with `tag`, most recent first, with their authors."
  def list_traces_for_tag(%Tag{id: id}) do
    Repo.all(
      from tr in Trace,
        join: tt in TraceTag,
        on: tt.trace_id == tr.id,
        where: tt.tag_id == ^id,
        order_by: [desc: tr.starts_at_utc, asc: tr.id],
        preload: [:author]
    )
  end

  @doc "Waypoints of the traces with `tag`, each with its trace."
  def list_waypoints_for_tag(%Tag{id: id}) do
    Repo.all(
      from w in Waypoint,
        join: tt in TraceTag,
        on: tt.trace_id == w.trace_id,
        where: tt.tag_id == ^id,
        order_by: [asc: w.trace_id, asc: w.position],
        preload: [:trace]
    )
  end

  @doc """
  Places of the published entries with `tag` (a checkin's place, a post's
  places) and of the waypoints of traces with `tag`, by name. Like the tag's
  entry lists, remote entries count only for a `:viewer_uri` who follows their
  author, and local ones only when `:scope` may see them.
  """
  def list_places_for_tag(%Tag{} = tag, opts \\ []) do
    viewer_uri = Keyword.get(opts, :viewer_uri)
    scope = Keyword.get(opts, :scope)

    uris =
      checkin_place_uris(tag, viewer_uri, scope) ++
        post_place_uris(tag, viewer_uri, scope) ++ waypoint_place_uris(tag)

    Repo.all(
      from p in Place,
        where: p.uri in ^Enum.uniq(uris),
        order_by: [asc: fragment("lower(?)", p.name), asc: p.id]
    )
  end

  defp checkin_place_uris(tag, viewer_uri, scope) do
    tag
    |> published_tagged_entries()
    |> Revix.Entries.Query.visible_to(viewer_uri)
    |> Revix.Entries.Query.audience(scope)
    |> where([e], not is_nil(e.place_uri))
    |> select([e], e.place_uri)
    |> Repo.all()
  end

  defp post_place_uris(tag, viewer_uri, scope) do
    tag
    |> published_tagged_entries()
    |> Revix.Entries.Query.visible_to(viewer_uri)
    |> Revix.Entries.Query.audience(scope)
    |> join(:inner, [e], ep in EntryPlace, on: ep.entry_uri == e.uri)
    |> select([_e, _et, ep], ep.place_uri)
    |> Repo.all()
  end

  defp waypoint_place_uris(%Tag{id: id}) do
    Repo.all(
      from w in Waypoint,
        join: tt in TraceTag,
        on: tt.trace_id == w.trace_id,
        where: tt.tag_id == ^id and not is_nil(w.place_uri),
        select: w.place_uri
    )
  end

  defp published_tagged_entries(%Tag{id: id}) do
    from e in Entry,
      join: et in EntryTag,
      on: et.entry_id == e.id,
      where: et.tag_id == ^id,
      where: not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at)
  end

  @doc """
  Other tags with the same slug or the same hashtag key, from any author or
  server: local ones first, then remote, with authors.
  """
  def list_matching_tags(%Tag{id: id, slug: slug, hashtag: hashtag}) do
    Repo.all(
      from t in Tag,
        where: t.id != ^id,
        where: ^same_slug_or_hashtag(slug, hashtag),
        order_by: [
          desc: t.origin == :local,
          asc: fragment("lower(?)", t.name),
          asc: t.author_uri
        ],
        preload: [:author]
    )
  end

  defp same_slug_or_hashtag(slug, nil), do: dynamic([t], t.slug == ^slug)

  defp same_slug_or_hashtag(slug, hashtag),
    do: dynamic([t], t.slug == ^slug or t.hashtag == ^hashtag)

  @doc "Every local tag's id, slug and update time, for the sitemap."
  def list_tag_sitemap_entries do
    Repo.all(
      from t in Tag,
        where: t.origin == :local,
        order_by: [asc: t.id],
        select: %{id: t.id, slug: t.slug, updated_at: t.updated_at}
    )
  end

  ## Permissions

  def can_create?(scope), do: Scope.contributor?(scope)

  def can_edit?(%Scope{person: %{uri: uri}}, %Tag{author_uri: uri}), do: true
  def can_edit?(_scope, _tag), do: false

  @doc "Whether the scope may attach `tag` to `item` (an entry or trace)."
  def can_tag?(%Scope{person: %{uri: uri}} = scope, %Tag{author_uri: uri}, %{author_uri: uri}),
    do: Scope.contributor?(scope)

  def can_tag?(_scope, _tag, _item), do: false

  ## Writing tags

  def create_tag(scope, attrs, uri_fn) do
    with :ok <- authorize(can_create?(scope)) do
      with_own_tags_locked(scope.person.uri, fn -> insert_tag(scope, attrs, uri_fn) end)
    end
  end

  defp insert_tag(scope, attrs, uri_fn) do
    id = Base58Id.autogenerate()

    %Tag{id: id, uri: uri_fn.(id), origin: :local}
    |> Tag.create_changeset(Map.put(attrs, "author_uri", scope.person.uri))
    |> Repo.insert()
  end

  @doc """
  The scope's own tag whose hashtag key or slug matches `name`'s, or a new one
  with that name.
  """
  def find_or_create_tag(scope, name, uri_fn) when is_binary(name) do
    name = String.trim(name)

    with :ok <- authorize(can_create?(scope)) do
      with_own_tags_locked(scope.person.uri, fn ->
        scope.person.uri
        |> own_tag_like(name)
        |> found_or_create(scope, name, uri_fn)
      end)
    end
  end

  defp own_tag_like(author_uri, name) do
    Repo.one(
      from t in Tag,
        where: t.author_uri == ^author_uri,
        where: ^same_slug_or_hashtag(Tag.slugify(name), Tag.hashtag_key(name)),
        order_by: [desc: t.hashtag == ^(Tag.hashtag_key(name) || "")],
        limit: 1
    )
  end

  defp found_or_create(%Tag{} = tag, _scope, _name, _uri_fn), do: {:ok, tag}
  defp found_or_create(nil, scope, name, uri_fn), do: insert_tag(scope, %{"name" => name}, uri_fn)

  def update_tag(scope, %Tag{} = tag, attrs, opts \\ []),
    do: edit(scope, tag, &Tag.update_changeset(&1, attrs), opts)

  def update_tag_slug(scope, %Tag{} = tag, attrs, opts \\ []),
    do: edit(scope, tag, &Tag.slug_changeset(&1, attrs), opts)

  defp edit(scope, tag, changeset_fn, opts) do
    with :ok <- authorize(can_edit?(scope, tag)) do
      with_own_tags_locked(tag.author_uri, fn -> update_tag_row(tag, changeset_fn, opts) end)
    end
  end

  defp update_tag_row(tag, changeset_fn, opts) do
    with {:ok, updated} <- tag |> changeset_fn.() |> Repo.update() do
      updated |> federated_entries() |> entries_changed(opts)
      {:ok, updated}
    end
  end

  def delete_tag(scope, %Tag{} = tag, opts \\ []) do
    with :ok <- authorize(can_edit?(scope, tag)),
         entries = federated_entries(tag),
         {:ok, deleted} <- tag |> Repo.delete(stale_error_field: :id) |> deleted_or_not_found() do
      entries_changed(entries, opts)
      {:ok, deleted}
    end
  end

  # Deleted elsewhere in the meantime.
  defp deleted_or_not_found({:ok, tag}), do: {:ok, tag}
  defp deleted_or_not_found({:error, _changeset}), do: {:error, :not_found}

  # Published local entries carry their tags when delivered.
  defp federated_entries(%Tag{id: id}) do
    Repo.all(
      from e in Entry,
        join: et in EntryTag,
        on: et.entry_id == e.id,
        where: et.tag_id == ^id and e.origin == :local,
        where: not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at)
    )
  end

  @doc """
  Re-delivers `entry` after its tags changed, if it federates: a published,
  live, local entry. New entries carry their tags in their Create instead.
  """
  def entry_retagged(entry, opts \\ [])

  def entry_retagged(
        %Entry{origin: :local, published_at_utc: %DateTime{}, tombstoned_at: nil} = entry,
        opts
      ) do
    entries_changed([entry], opts)
    :ok
  end

  def entry_retagged(%Entry{}, _opts), do: :ok

  defp entries_changed(entries, opts),
    do: Keyword.get(opts, :on_entries_changed, &redeliver/1).(entries)

  defp redeliver(entries), do: Enum.each(entries, &Revix.Entries.enqueue_delivery(&1, "Update"))

  ## Tagging

  def tag_entry(scope, %Entry{} = entry, %Tag{} = tag) do
    with :ok <- authorize(can_tag?(scope, tag, entry)) do
      EntryTag
      |> Repo.get_by(entry_id: entry.id, tag_id: tag.id)
      |> insert_unless_present(%EntryTag{entry_id: entry.id, tag_id: tag.id})
    end
  end

  def untag_entry(scope, %Entry{} = entry, %Tag{} = tag) do
    with :ok <- authorize(can_tag?(scope, tag, entry)) do
      EntryTag |> Repo.get_by(entry_id: entry.id, tag_id: tag.id) |> delete_if_present()
    end
  end

  def tag_trace(scope, %Trace{} = trace, %Tag{} = tag) do
    with :ok <- authorize(can_tag?(scope, tag, trace)) do
      TraceTag
      |> Repo.get_by(trace_id: trace.id, tag_id: tag.id)
      |> insert_unless_present(%TraceTag{trace_id: trace.id, tag_id: tag.id})
    end
  end

  def untag_trace(scope, %Trace{} = trace, %Tag{} = tag) do
    with :ok <- authorize(can_tag?(scope, tag, trace)) do
      TraceTag |> Repo.get_by(trace_id: trace.id, tag_id: tag.id) |> delete_if_present()
    end
  end

  defp insert_unless_present(nil, link), do: Repo.insert(link)
  defp insert_unless_present(existing, _link), do: {:ok, existing}

  defp delete_if_present(nil), do: {:error, :not_found}

  defp delete_if_present(link) do
    Repo.delete!(link)
    :ok
  end

  ## Federation

  @doc """
  Makes a remote entry's tags match the hashtags it was sent with
  (`%{name, href}` maps), as tags of the entry's author keyed by hashtag, then
  deletes that author's remote tags nothing uses any more, all under the
  author's lock. Local entries are left alone (their tags are set here), and so
  are replies, which tag pages never list.
  """
  def sync_remote_entry_tags(%Entry{origin: :remote, in_reply_to_uri: nil} = entry, hashtags) do
    with_author_lock(entry.author_uri, fn -> replace_remote_tags(entry, hashtags) end)
  end

  def sync_remote_entry_tags(%Entry{}, _hashtags), do: :ok

  defp replace_remote_tags(entry, hashtags) do
    tag_ids =
      hashtags
      |> Enum.map(&%{&1 | name: String.slice(&1.name, 0, Tag.name_max())})
      |> Enum.reject(&is_nil(Tag.hashtag_key(&1.name)))
      |> Enum.uniq_by(&Tag.hashtag_key(&1.name))
      |> Enum.map(&upsert_remote_tag(entry.author_uri, &1).id)

    set_entry_tags(entry, tag_ids)
    delete_unused_remote_tags(entry.author_uri)
  end

  @doc """
  Links `entry` to exactly the tags in `tag_ids`, without checking who may
  tag it or re-delivering it.
  """
  def set_entry_tags(%Entry{id: entry_id}, tag_ids) do
    Repo.delete_all(
      from et in EntryTag, where: et.entry_id == ^entry_id and et.tag_id not in ^tag_ids
    )

    Repo.insert_all(
      EntryTag,
      Enum.map(tag_ids, &link_row(entry_id, &1)),
      on_conflict: :nothing,
      conflict_target: [:entry_id, :tag_id]
    )

    :ok
  end

  defp upsert_remote_tag(author_uri, %{name: name, href: href}) do
    %Tag{id: Base58Id.autogenerate()}
    |> Tag.remote_changeset(%{
      author_uri: author_uri,
      name: name,
      slug: Tag.slugify(name),
      hashtag: Tag.hashtag_key(name),
      uri: href
    })
    |> Repo.insert!(
      on_conflict: {:replace, [:name, :slug, :uri, :updated_at]},
      conflict_target: [:author_uri, :hashtag],
      returning: true
    )
  end

  defp link_row(entry_id, tag_id) do
    now = DateTime.utc_now(:second)

    %{
      id: Base58Id.autogenerate(),
      entry_id: entry_id,
      tag_id: tag_id,
      inserted_at: now,
      updated_at: now
    }
  end

  @doc "Deletes `author_uri`'s remote tags that no entry or trace uses."
  def delete_unused_remote_tags(author_uri) do
    with_author_lock(author_uri, fn ->
      Repo.delete_all(
        from t in Tag,
          where: t.author_uri == ^author_uri and t.origin == :remote,
          where: fragment("NOT EXISTS (SELECT 1 FROM entry_tags WHERE tag_id = ?)", t.id),
          where: fragment("NOT EXISTS (SELECT 1 FROM trace_tags WHERE tag_id = ?)", t.id)
      )

      :ok
    end)
  end

  # Syncs and sweeps of one author's remote tags run one at a time, each in a
  # transaction, so a sweep never deletes a tag another sync is about to link.
  # The lock lasts until the transaction ends; the two-key form keeps it apart
  # from other advisory locks, like Oban's.
  defp with_author_lock(author_uri, fun) do
    {:ok, result} =
      Repo.transaction(fn ->
        lock_author_tags(author_uri)
        fun.()
      end)

    result
  end

  # Local tag writes hold the same lock, so concurrent writers (an import and
  # the tag editor) can't both claim one slug or hashtag. A unique violation
  # would abort an import's whole transaction. `fun` returns `{:ok, _}` or
  # `{:error, _}`; an error rolls back.
  defp with_own_tags_locked(author_uri, fun) do
    Repo.transaction(fn ->
      lock_author_tags(author_uri)
      fun.() |> ok_or_rollback()
    end)
  end

  defp ok_or_rollback({:ok, value}), do: value
  defp ok_or_rollback({:error, reason}), do: Repo.rollback(reason)

  defp lock_author_tags(author_uri) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext('revix.tags'), hashtext($1))", [author_uri])

    :ok
  end

  ## Helpers

  defp authorize(true), do: :ok
  defp authorize(false), do: {:error, :unauthorized}
end
