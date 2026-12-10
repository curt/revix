defmodule Revix.Imports do
  @moduledoc """
  Writes content brought in from another system, for the import API.

  Each `put_*` function takes the owner's scope, the id the source chose (an
  11-character Base58 string), the attributes, and options:

    * `:overwrite` — replace an object that already exists (default `false`,
      which leaves it alone)
    * `:uri_fn` / `:url_fn` — build the object's URI and canonical URL, so
      this module needn't call the web layer
    * `:tag_uri_fn` — builds a new tag's URI, for `put_entry/4` with tags

  They return `{:ok, :created | :skipped | :overwritten, object}`, or
  `{:error, reason}` where reason is `:forbidden`, `:invalid_id`, `:conflict`
  (the id belongs to a remote object or someone else's), or a changeset.

  Nothing written here is broadcast, delivered, or notified: imported content
  arrives as history, not as news.
  """

  import Ecto.Query

  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.EntryPlaces
  alias Revix.Media
  alias Revix.Media.EntryImage
  alias Revix.Media.Image
  alias Revix.People.Scope
  alias Revix.Places
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Tags
  alias Revix.Tags.EntryTag
  alias Revix.Tags.Tag

  @max_references 64

  def put_place(%Scope{role: :owner}, id, attrs, opts) do
    with :ok <- valid_id(id) do
      with_import_lock(:place, id, fn ->
        place = Repo.get(Place, id)

        place
        |> decide(place_owned?(place), overwrite?(opts))
        |> write_place(place, id, attrs, opts)
      end)
    end
  end

  def put_place(_scope, _id, _attrs, _opts), do: {:error, :forbidden}

  defp place_owned?(%Place{origin: :local}), do: true
  defp place_owned?(_place), do: false

  defp write_place(:insert, nil, id, attrs, opts) do
    %Place{id: id, origin: :local, uri: Keyword.fetch!(opts, :uri_fn).(id)}
    |> place_changeset(attrs, opts)
    |> Repo.insert()
    |> tagged(:created)
  end

  defp write_place(:overwrite, place, _id, attrs, opts) do
    place
    |> place_changeset(attrs, opts)
    |> Places.save_local_place(
      Keyword.fetch!(opts, :checkin_uri_fn),
      Keyword.fetch!(opts, :checkin_url_fn)
    )
    |> tagged(:overwritten)
  end

  defp write_place(action, place, _id, _attrs, _opts), do: settled(action, place)

  defp place_changeset(place, attrs, opts) do
    place
    |> Place.import_changeset(attrs)
    |> Places.put_canonical_url(Keyword.fetch!(opts, :url_fn))
  end

  def put_image(%Scope{role: :owner} = scope, id, attrs, opts) do
    with :ok <- valid_id(id) do
      # Image processing and object storage must not pin a database connection.
      :global.trans({{__MODULE__, :image, id}, self()}, fn ->
        image = Repo.get(Image, id)

        image
        |> decide(authored?(image, scope), overwrite?(opts))
        |> write_image(image, id, image_attrs(attrs, scope))
      end)
    end
  end

  def put_image(_scope, _id, _attrs, _opts), do: {:error, :forbidden}

  defp write_image(:insert, nil, id, attrs),
    do: attrs |> Media.create_image(id: id) |> tagged(:created)

  defp write_image(:overwrite, image, _id, attrs),
    do: image |> Media.replace_image(attrs) |> tagged(:overwritten)

  defp write_image(action, image, _id, _attrs), do: settled(action, image)

  # Only the file, alt text, and caption come from the caller; the author and
  # the file's details are set here.
  defp image_attrs(attrs, scope) do
    file = attrs["file"]

    %{file: file, alt: attrs["alt"], caption: attrs["caption"], author_uri: scope.person.uri}
    |> Map.merge(upload_details(file))
  end

  defp upload_details(%Plug.Upload{content_type: type, filename: name}),
    do: %{content_type: type, original_filename: name}

  defp upload_details(_file), do: %{}

  defp authored?(%{author_uri: uri}, %Scope{person: %{uri: uri}}), do: true
  defp authored?(_object, _scope), do: false

  @doc """
  Creates or replaces a checkin or post. Besides the entry's own fields,
  `attrs` names what it refers to, by id: `"place_id"` for a checkin's place,
  `"place_ids"` for a post's places, and `"image_ids"` for its photos in
  order. Each must already exist, places as local ones and photos as the
  owner's; the first that doesn't is returned as
  `{:error, {:missing, :place | :image, id}}`.

  `url_fn` gets the entry's `:id`, `:type`, `:name`, and `:published_at_local`,
  plus `:place` (a checkin's place, otherwise `nil`).

  `"tags"`, a list of names, sets the entry's tags exactly: each becomes the
  owner's tag with the same hashtag or slug, created if need be. Names
  sharing a slug count once toward the limit. Without `"tags"`, the entry's
  tags are left as they are. Like any import, a tag change isn't delivered,
  so copies already federated keep their old tags.

  Replacing an entry replaces its photos and places but never changes the
  places themselves. Photos it no longer shows are deleted unless another
  entry shows them.
  """
  def put_entry(%Scope{role: :owner} = scope, id, attrs, opts) do
    with :ok <- valid_id(id),
         {:ok, type} <- entry_type(attrs["type"]),
         {:ok, tags} <- tag_names(attrs["tags"]) do
      with_import_lock(:entry, id, fn ->
        entry = Repo.get(Entry, id)
        write = %{id: id, type: type, scope: scope, attrs: attrs, tags: tags, opts: opts}

        entry
        |> decide(entry_owned?(entry, scope, type), overwrite?(opts))
        |> write_entry(entry, write)
      end)
    end
  end

  def put_entry(_scope, _id, _attrs, _opts), do: {:error, :forbidden}

  defp entry_type("checkin"), do: {:ok, :checkin}
  defp entry_type("post"), do: {:ok, :post}
  defp entry_type(_type), do: {:error, :invalid_type}

  defp tag_names(nil), do: {:ok, :keep}

  defp tag_names(names) when is_list(names) do
    case Enum.all?(names, &is_binary/1) do
      true -> usable_tag_names(names)
      false -> {:error, :invalid_tags}
    end
  end

  defp tag_names(_names), do: {:error, :invalid_tags}

  defp usable_tag_names(names) do
    case Enum.find(names, &(not usable_tag_name?(String.trim(&1)))) do
      nil -> names |> Enum.uniq_by(&Tag.slugify/1) |> within_tag_limit()
      name -> unusable_tag_name(name)
    end
  end

  defp within_tag_limit(names) when length(names) > @max_references,
    do: {:error, {:too_many_tags, @max_references}}

  defp within_tag_limit(names), do: {:ok, names}

  # A tag needs a slug, and a blank name has none.
  defp usable_tag_name?(name),
    do: String.length(name) <= Tag.name_max() and Tag.slugify(name) != ""

  defp unusable_tag_name(name) do
    case String.trim(name) do
      "" -> {:error, :invalid_tags}
      trimmed -> {:error, {:invalid_tag, trimmed}}
    end
  end

  defp entry_owned?(
         %Entry{origin: :local, author_uri: uri, type: type},
         %Scope{person: %{uri: uri}},
         type
       ),
       do: true

  defp entry_owned?(_entry, _scope, _type), do: false

  defp entry_refs(:checkin, attrs, scope) do
    with {:ok, place} <- fetch_ref(:place, attrs["place_id"], &local_place/1),
         {:ok, images} <- fetch_refs(:image_ids, attrs["image_ids"], &owned_images(&1, scope)) do
      {:ok, %{place: place, places: [], images: images}}
    end
  end

  defp entry_refs(:post, attrs, scope) do
    with {:ok, places} <- fetch_refs(:place_ids, attrs["place_ids"], &local_places/1),
         {:ok, images} <- fetch_refs(:image_ids, attrs["image_ids"], &owned_images(&1, scope)) do
      {:ok, %{place: nil, places: places, images: images}}
    end
  end

  defp fetch_refs(_field, ids, _fetch) when ids in [nil, []], do: {:ok, []}

  defp fetch_refs(field, ids, fetch) when is_list(ids) do
    {within_limit, remaining} = Enum.split(ids, @max_references)

    case remaining do
      [] -> load_refs(field, Enum.uniq(within_limit), fetch)
      _ -> {:error, {:too_many_ids, field, @max_references}}
    end
  end

  defp fetch_refs(field, _ids, _fetch), do: {:error, {:invalid_ids, field}}

  defp load_refs(field, ids, fetch) do
    valid_ids = Enum.filter(ids, &match?({:ok, _}, Base58Id.cast(&1)))
    refs = Map.new(fetch.(valid_ids), &{&1.id, &1})
    kind = if field == :place_ids, do: :place, else: :image

    case Enum.find_index(ids, &(not Map.has_key?(refs, &1))) do
      nil -> {:ok, Enum.map(ids, &Map.fetch!(refs, &1))}
      index -> {:error, {:missing, kind, Enum.at(ids, index)}}
    end
  end

  defp fetch_ref(kind, id, fetch) do
    with {:ok, valid} <- Base58Id.cast(id),
         %{} = found <- fetch.(valid) do
      {:ok, found}
    else
      _ -> {:error, {:missing, kind, id}}
    end
  end

  defp local_place(id), do: Repo.get_by(Place, id: id, origin: :local)

  defp local_places(ids) do
    Repo.all(from p in Place, where: p.id in ^ids and p.origin == :local)
  end

  defp owned_images(ids, scope) do
    Repo.all(
      from i in Image,
        where: i.id in ^ids and i.author_uri == ^scope.person.uri,
        order_by: i.id,
        lock: "FOR KEY SHARE"
    )
  end

  defp write_entry(:overwrite, %Entry{tombstoned_at: %DateTime{}}, _write),
    do: {:error, :conflict}

  defp write_entry(action, entry, write) when action in [:insert, :overwrite] do
    Repo.transaction(fn ->
      case entry_refs(write.type, write.attrs, write.scope) do
        {:ok, refs} -> persist_entry(action, entry, Map.put(write, :refs, refs))
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> committed()
  end

  defp write_entry(action, entry, _write), do: settled(action, entry)

  defp persist_entry(:insert, nil, write) do
    %Entry{
      id: write.id,
      type: write.type,
      origin: :local,
      uri: Keyword.fetch!(write.opts, :uri_fn).(write.type, write.id),
      author_uri: write.scope.person.uri
    }
    |> save_entry(write, &Repo.insert/1, :created)
  end

  defp persist_entry(:overwrite, entry, write),
    do: save_entry(entry, write, &Repo.update/1, :overwritten)

  defp save_entry(entry, write, persist, status) do
    entry
    |> entry_changeset(write.type, write.attrs)
    |> put_place_uri(write.refs.place)
    |> put_entry_url(write.refs.place, Keyword.fetch!(write.opts, :url_fn))
    |> persist.()
    |> attach_refs(write.refs, status)
    |> retag(write)
  end

  defp entry_changeset(entry, :checkin, attrs), do: Entry.import_checkin_changeset(entry, attrs)
  defp entry_changeset(entry, :post, attrs), do: Entry.import_post_changeset(entry, attrs)

  defp put_place_uri(changeset, nil), do: changeset

  defp put_place_uri(changeset, place),
    do: Ecto.Changeset.put_change(changeset, :place_uri, place.uri)

  defp put_entry_url(%{valid?: false} = changeset, _place, _url_fn), do: changeset

  defp put_entry_url(changeset, place, url_fn) do
    fields =
      ~w(id type name published_at_local)a
      |> Map.new(&{&1, Ecto.Changeset.get_field(changeset, &1)})
      |> Map.put(:place, place)

    Ecto.Changeset.put_change(changeset, :url, url_fn.(fields))
  end

  defp attach_refs({:ok, entry}, refs, status) do
    dropped = replace_images(entry, refs.images)
    replace_places(entry, refs.places)
    {status, entry, dropped}
  end

  defp attach_refs({:error, changeset}, _refs, _status), do: Repo.rollback(changeset)

  defp retag(result, %{tags: :keep}), do: result

  defp retag({_status, entry, _dropped} = result, write) do
    uri_fn = Keyword.fetch!(write.opts, :tag_uri_fn)
    Tags.lock_author_tags(write.scope.person.uri)
    tag_ids = Enum.map(write.tags, &own_tag(write.scope, &1, uri_fn).id)

    Repo.delete_all(
      from et in EntryTag, where: et.entry_id == ^entry.id and et.tag_id not in ^tag_ids
    )

    Enum.each(
      tag_ids,
      &Repo.insert!(%EntryTag{entry_id: entry.id, tag_id: &1},
        on_conflict: :nothing,
        conflict_target: [:entry_id, :tag_id]
      )
    )

    result
  end

  # Names are checked and the tag lock held, so creating can't fail.
  defp own_tag(scope, name, uri_fn) do
    {:ok, tag} = Tags.find_or_create_tag(scope, name, uri_fn)
    tag
  end

  defp replace_images(entry, images) do
    attached = from(ei in EntryImage, where: ei.entry_id == ^entry.id, select: ei.image_id)
    previous = Repo.all(attached)
    Repo.delete_all(attached)

    images
    |> Enum.with_index()
    |> Enum.each(fn {image, position} ->
      {:ok, _} = Media.attach_image_to_entry(entry.id, image.id, position)
    end)

    previous -- Enum.map(images, & &1.id)
  end

  defp replace_places(%Entry{type: :post} = entry, places) do
    wanted = Enum.map(places, & &1.uri)
    current = Enum.map(EntryPlaces.get_places_for_entry(entry.uri), & &1.place_uri)

    Enum.each(current -- wanted, &EntryPlaces.remove_place(entry.uri, &1))
    Enum.each(wanted, fn uri -> {:ok, _} = EntryPlaces.add_place(entry.uri, uri) end)
  end

  defp replace_places(_checkin, _places), do: :ok

  defp committed({:ok, {status, entry, dropped}}) do
    Media.delete_orphaned_images(dropped)
    {:ok, status, entry}
  end

  defp committed({:error, reason}), do: {:error, reason}

  # What to do with an id: create it, leave it, replace it, or refuse it.
  defp decide(nil, _owned?, _overwrite?), do: :insert
  defp decide(_existing, false, _overwrite?), do: :conflict
  defp decide(_existing, true, false), do: :skip
  defp decide(_existing, true, true), do: :overwrite

  defp settled(:skip, existing), do: {:ok, :skipped, existing}
  defp settled(:conflict, _existing), do: {:error, :conflict}

  defp tagged({:ok, object}, status), do: {:ok, status, object}
  defp tagged(error, _status), do: error

  # A session lock lets database writes commit before orphan cleanup runs.
  defp with_import_lock(kind, id, callback) do
    key = "revix/import/#{kind}/#{id}"

    Repo.checkout(fn ->
      Repo.query!("SELECT pg_advisory_lock(hashtextextended($1, 0))", [key])

      try do
        callback.()
      after
        Repo.query!("SELECT pg_advisory_unlock(hashtextextended($1, 0))", [key])
      end
    end)
  end

  defp valid_id(id), do: valid_id_cast(Base58Id.cast(id))
  defp valid_id_cast({:ok, _id}), do: :ok
  defp valid_id_cast(:error), do: {:error, :invalid_id}

  defp overwrite?(opts), do: Keyword.get(opts, :overwrite, false)
end
