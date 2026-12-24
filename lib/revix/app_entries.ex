defmodule Revix.AppEntries do
  @moduledoc """
  Writes a person's own check-ins and posts for the app API: checks what a
  request names (`Revix.Entries.References`, companions), then saves through
  `Revix.Entries`, so drafts, publishing and delivery match the web forms.
  Only an entry's author may change it.

  `urls` holds the web layer's URL builders: `:checkin_uri`, `:checkin_url`,
  `:post_uri`, `:post_url` and `:tag_uri`.

  Each write is one transaction: the entry, its photos and its tags are all
  saved or none is. Broadcasts and deliveries follow the commit.

  Results are `{:ok, entry}`, with the entry loaded for display, or
  `{:error, reason}`: `:not_found`, `:forbidden` (someone else's entry, a
  new post by anyone but the owner, or tags from a person who may not tag),
  `:not_draft`, a changeset, an error
  from `Revix.Entries.References`, or for companions
  `{:missing, :person, uri}`, `{:invalid_ids, :companion_uris}` or
  `{:too_many_ids, :companion_uris, max}`, or one from `Revix.AppIdempotency`.
  """

  alias Revix.AppIdempotency
  alias Revix.Ecto.StorableText
  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Entries.References
  alias Revix.Media
  alias Revix.People
  alias Revix.People.Scope
  alias Revix.Repo
  alias Revix.Tags

  @checkin_fields ~w(content visibility starts_at_local starts_tz)
  @post_fields ~w(name content visibility published_tz)

  @doc """
  A new check-in at `"place_id"`, a draft unless `"publish"` is `true`, with
  `"image_ids"`, `"tags"` (names) and `"companion_uris"`. Opts: `:once`, a
  `{grant_id, key}` to create it at most once (`Revix.AppIdempotency`), and
  `:now`.
  """
  def create_checkin(scope, attrs, urls, opts \\ []) do
    create_once(:checkin, scope, opts, &new_checkin(scope, attrs, urls, &1))
  end

  defp new_checkin(scope, attrs, urls, remember) do
    with {:ok, place} <- References.place(attrs["place_id"]),
         {:ok, companion_uris} <- companions(attrs["companion_uris"]) do
      scope
      |> Entries.save_new_checkin(
        place,
        Map.take(attrs, @checkin_fields),
        urls.checkin_uri,
        urls.checkin_url,
        mode: mode(attrs),
        companion_uris: companion_uris,
        attach: &attach_new(&1, scope, attrs, urls, remember)
      )
    end
  end

  @doc "A new post by the owner, with `\"place_ids\"`; otherwise as `create_checkin/4`."
  def create_post(scope, attrs, urls, opts \\ []) do
    with :ok <- may_post(scope) do
      create_once(:post, scope, opts, &new_post(scope, attrs, urls, &1))
    end
  end

  defp new_post(scope, attrs, urls, remember) do
    with {:ok, places} <- References.places(attrs["place_ids"]),
         {:ok, companion_uris} <- companions(attrs["companion_uris"]) do
      scope
      |> Entries.save_new_post(
        Map.take(attrs, @post_fields),
        urls.post_uri,
        urls.post_url,
        mode: mode(attrs),
        companion_uris: companion_uris,
        place_uris: Enum.map(places, & &1.uri),
        attach: &attach_new(&1, scope, attrs, urls, remember)
      )
    end
  end

  @doc """
  Edits the author's check-in. `"image_ids"` and `"tags"`, when given,
  replace the current ones. A published check-in's Update is delivered.
  """
  def update_checkin(scope, id, attrs, urls) do
    fn ->
      with {:ok, checkin} <- own_locked(:checkin, id, scope),
           {:ok, updated} <-
             Entries.update_local_checkin(checkin, Map.take(attrs, @checkin_fields), scope.role,
               enqueue_delivery: false
             ) do
        attached(updated, scope, attrs, urls)
      end
    end
    |> Repo.transact()
    |> updated(scope)
  end

  @doc "Edits the author's post; see `update_checkin/4`."
  def update_post(scope, id, attrs, urls) do
    fn ->
      with {:ok, post} <- own_locked(:post, id, scope),
           {:ok, updated} <- save_post(post, Map.take(attrs, @post_fields), scope, urls) do
        attached(updated, scope, attrs, urls)
      end
    end
    |> Repo.transact()
    |> updated(scope)
  end

  @doc "Publishes the author's draft check-in and delivers its Create."
  def publish_checkin(scope, id) do
    with {:ok, checkin} <- own(:checkin, id, scope),
         {:ok, published} <- Entries.publish_draft_checkin(checkin) do
      reload(published, scope)
    end
  end

  @doc "Publishes the author's draft post in `\"published_tz\"`; see `publish_checkin/2`."
  def publish_post(scope, id, attrs, urls) do
    with {:ok, post} <- own(:post, id, scope),
         {:ok, published} <-
           Entries.publish_draft_post(
             post,
             Map.take(attrs, ["published_tz"]),
             urls.post_url
           ) do
      reload(published, scope)
    end
  end

  @doc "The person's published check-ins and posts, newest first; `:limit` (default 50)."
  def list_own_entries(%Scope{person: person} = scope, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)

    Entries.get_recent_checkins_for_person(person, limit, scope: scope)
    |> Enum.concat(Entries.get_recent_posts_for_person(person, limit, scope: scope))
    |> Enum.sort_by(& &1.published_at_utc, {:desc, DateTime})
    |> Enum.take(limit)
  end

  # As on the web, where only the owner opens the new-post page.
  defp may_post(scope), do: if(Scope.owner?(scope), do: :ok, else: {:error, :forbidden})

  defp mode(%{"publish" => true}), do: :publish
  defp mode(_attrs), do: :draft

  defp refs(scope, attrs) do
    with {:ok, images} <- images(scope, attrs["image_ids"]),
         {:ok, tags} <- tags(scope, attrs["tags"]) do
      {:ok, %{images: images, tags: tags}}
    end
  end

  defp images(_scope, nil), do: {:ok, :keep}
  defp images(scope, ids), do: References.images(ids, scope)

  defp tags(_scope, nil), do: {:ok, :keep}
  defp tags(_scope, []), do: {:ok, []}

  defp tags(scope, names) when is_list(names),
    do: scope |> Tags.can_create?() |> tags_allowed(names)

  defp tags(_scope, names), do: References.tag_names(names)

  defp tags_allowed(true, names), do: References.tag_names(names)
  defp tags_allowed(false, _names), do: {:error, :forbidden}

  defp companions(nil), do: {:ok, []}

  defp companions(uris) when is_list(uris) do
    cond do
      length(uris) > References.max() ->
        {:error, {:too_many_ids, :companion_uris, References.max()}}

      Enum.all?(uris, &(is_binary(&1) and StorableText.storable?(&1))) ->
        known_people(uris)

      true ->
        {:error, {:invalid_ids, :companion_uris}}
    end
  end

  defp companions(_uris), do: {:error, {:invalid_ids, :companion_uris}}

  defp known_people(uris) do
    known = People.get_people_by_uris(uris)

    case Enum.find(uris, &(not Map.has_key?(known, &1))) do
      nil -> {:ok, uris}
      uri -> {:error, {:missing, :person, uri}}
    end
  end

  # Inside the write's transaction, so the images stay locked against
  # deletion until it commits. Returns the ids of images the entry no
  # longer shows. Without images or tags, a new entry has none.
  defp attach(entry, scope, attrs, tag_uri) do
    with {:ok, refs} <- refs(scope, attrs),
         :ok <- put_tags(entry, scope, refs.tags, tag_uri) do
      {:ok, put_images(entry, refs.images)}
    end
  end

  defp attached(entry, scope, attrs, urls) do
    with {:ok, dropped} <- attach(entry, scope, attrs, urls.tag_uri) do
      {:ok, {entry, dropped}}
    end
  end

  defp put_images(_entry, :keep), do: []

  defp put_images(entry, images),
    do: Media.replace_entry_images(entry.id, Enum.map(images, & &1.id))

  defp put_tags(_entry, _scope, :keep, _tag_uri), do: :ok

  defp put_tags(entry, scope, names, tag_uri) do
    names
    |> Enum.reduce_while({:ok, []}, &own_tag(scope, &1, tag_uri, &2))
    |> tag_with(entry)
  end

  defp own_tag(scope, name, tag_uri, {:ok, ids}) do
    case Tags.find_or_create_tag(scope, name, tag_uri) do
      {:ok, tag} -> {:cont, {:ok, [tag.id | ids]}}
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp tag_with({:ok, ids}, entry), do: Tags.set_entry_tags(entry, ids)
  defp tag_with(error, _entry), do: error

  defp create_once(type, scope, opts, create) do
    opts
    |> Keyword.get(:once)
    |> AppIdempotency.run(type, opts, create)
    |> created(scope)
  end

  defp created({:ok, entry, _after_commit}, scope), do: reload(entry, scope)
  defp created({:repeat, entry}, scope), do: reload(entry, scope)
  defp created(error, _scope), do: error

  # First, so a racing retry waits before it touches photos or tags.
  defp attach_new(entry, scope, attrs, urls, remember) do
    with {:ok, entry} <- remember.(entry), do: attach(entry, scope, attrs, urls.tag_uri)
  end

  defp save_post(%Entry{published_at_utc: nil} = post, attrs, _scope, _urls),
    do: Entries.update_draft_post(post, attrs)

  defp save_post(post, attrs, scope, urls) do
    Entries.update_local_post(post, attrs, scope.role, urls.post_url, enqueue_delivery: false)
  end

  defp updated({:ok, {entry, dropped}}, scope) do
    Media.delete_orphaned_images(dropped)
    deliver_update(entry)
    reload(entry, scope)
  end

  defp updated(error, _scope), do: error

  defp deliver_update(%Entry{published_at_utc: %DateTime{}} = entry),
    do: Entries.enqueue_delivery(entry, "Update")

  defp deliver_update(_draft), do: :ok

  defp own(type, id, scope), do: type |> fetch(id, scope) |> authored(scope)

  # Read again once locked: it may have been published since.
  defp own_locked(type, id, scope) do
    with {:ok, entry} <- own(type, id, scope) do
      Entries.lock_entry(entry)
      own(type, id, scope)
    end
  end

  defp fetch(:checkin, id, scope), do: Entries.get_local_checkin(id, scope)
  defp fetch(:post, id, scope), do: Entries.get_local_post(id, scope)

  defp authored({:ok, %Entry{author_uri: uri} = entry}, %Scope{person: %{uri: uri}}),
    do: {:ok, entry}

  defp authored({:ok, _entry}, _scope), do: {:error, :forbidden}
  defp authored(error, _scope), do: error

  defp reload(%Entry{type: type, id: id}, scope), do: fetch(type, id, scope)
end
