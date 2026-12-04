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

  alias Revix.Entries.Entry
  alias Revix.People.Scope
  alias Revix.Repo
  alias Revix.Tags.{EntryTag, Tag, TraceTag}
  alias Revix.Traces.Trace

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

  @doc "A map of entry id to its tags, by name. Entries without tags are left out."
  def tags_by_entry_ids([]), do: %{}

  def tags_by_entry_ids(entry_ids) do
    from(t in Tag,
      join: et in EntryTag,
      on: et.tag_id == t.id,
      where: et.entry_id in ^entry_ids,
      order_by: ^by_name(),
      select: {et.entry_id, t}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc "The scope's own tags whose name or slug contains `query`, by name."
  def search_own_tags(%Scope{person: %{uri: author_uri}}, query) when is_binary(query),
    do: query |> String.trim() |> search_own(author_uri)

  defp search_own("", _author_uri), do: []

  defp search_own(query, author_uri) do
    pattern = "%" <> escape_like(query) <> "%"

    Repo.all(
      from t in Tag,
        where: t.author_uri == ^author_uri,
        where: ilike(t.name, ^pattern) or ilike(t.slug, ^pattern),
        order_by: ^by_name(),
        limit: @search_limit
    )
  end

  defp escape_like(text), do: String.replace(text, ~r/[\\%_]/, "\\\\\\0")

  defp by_name, do: [asc: dynamic([t], fragment("lower(?)", t.name)), asc: :id]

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
      id = Revix.Ecto.Base58Id.autogenerate()

      %Tag{id: id, uri: uri_fn.(id), origin: :local}
      |> Tag.create_changeset(Map.put(attrs, "author_uri", scope.person.uri))
      |> Repo.insert()
    end
  end

  @doc "The scope's own tag whose slug matches `name`'s, or a new one with that name."
  def find_or_create_tag(scope, name, uri_fn) when is_binary(name) do
    name = String.trim(name)

    with :ok <- authorize(can_create?(scope)) do
      Tag
      |> Repo.get_by(author_uri: scope.person.uri, slug: Tag.slugify(name))
      |> found_or_create(scope, name, uri_fn)
    end
  end

  defp found_or_create(%Tag{} = tag, _scope, _name, _uri_fn), do: {:ok, tag}
  defp found_or_create(nil, scope, name, uri_fn), do: create_tag(scope, %{"name" => name}, uri_fn)

  def update_tag(scope, %Tag{} = tag, attrs, opts \\ []),
    do: edit(scope, tag, &Tag.update_changeset(&1, attrs), opts)

  def update_tag_slug(scope, %Tag{} = tag, attrs, opts \\ []),
    do: edit(scope, tag, &Tag.slug_changeset(&1, attrs), opts)

  defp edit(scope, tag, changeset_fn, opts) do
    with :ok <- authorize(can_edit?(scope, tag)),
         {:ok, updated} <- tag |> changeset_fn.() |> Repo.update() do
      updated |> federated_entries() |> entries_changed(opts)
      {:ok, updated}
    end
  end

  def delete_tag(scope, %Tag{} = tag, opts \\ []) do
    with :ok <- authorize(can_edit?(scope, tag)) do
      entries = federated_entries(tag)

      tag
      |> Repo.delete()
      |> tap_ok(fn _ -> entries_changed(entries, opts) end)
    end
  end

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

  ## Helpers

  defp authorize(true), do: :ok
  defp authorize(false), do: {:error, :unauthorized}

  defp tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  defp tap_ok(result, _fun), do: result
end
