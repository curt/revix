defmodule Revix.Imports do
  @moduledoc """
  Writes content brought in from another system, for the import API.

  Each `put_*` function takes the owner's scope, the id the source chose (a
  64-bit integer as 11 Base58 characters, `jpXCZedGfVQ` at most), the
  attributes, and options:

    * `:overwrite` — replace an object that already exists (default `false`,
      which leaves it alone)
    * `:uri_fn` / `:url_fn` — build the object's URI and canonical URL, so
      this module needn't call the web layer
    * `:tag_uri_fn` — builds a new tag's URI, for `put_entry/4` with tags

  `put_person/4` never overwrites, and `put_entry/4` also takes notes, by
  any local author.

  They return `{:ok, :created | :skipped | :overwritten, object}`, or
  `{:error, reason}` where reason is `:forbidden`, `:invalid_id`, `:conflict`
  (the id belongs to a remote object or someone else's), or a changeset.

  Nothing written here is broadcast, delivered, or notified: imported content
  arrives as history, not as news.
  """

  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.Entries.References
  alias Revix.EntryPlaces
  alias Revix.Media
  alias Revix.Media.Image
  alias Revix.People
  alias Revix.People.Person
  alias Revix.People.Scope
  alias Revix.Places
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Tags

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
  Creates a local person, given `"email"`, `"display_name"`, and optionally
  a `"notification_schedule"` (default `"none"`) and an `"avatar"` upload:
  confirmed, with keys. A local
  person who already has the email or the id is returned as `:skipped`,
  under their own id and email. People are never overwritten.
  """
  def put_person(%Scope{role: :owner}, id, attrs, opts) do
    with :ok <- valid_id(id),
         :ok <- valid_avatar(attrs["avatar"]) do
      # Avatar storage must not pin a database connection.
      :global.trans({{__MODULE__, :person, id}, self()}, fn ->
        attrs["email"]
        |> email_owner()
        |> write_person(id, attrs, opts)
      end)
    end
  end

  def put_person(_scope, _id, _attrs, _opts), do: {:error, :forbidden}

  # Only an uploaded file will do; a string could name a path or URL.
  defp valid_avatar(nil), do: :ok
  defp valid_avatar(%Plug.Upload{}), do: :ok
  defp valid_avatar(_avatar), do: {:error, :invalid_avatar}

  defp email_owner(email) when is_binary(email), do: People.get_person_by_email(email)
  defp email_owner(_email), do: nil

  defp write_person(%Person{origin: :local} = person, _id, _attrs, _opts),
    do: {:ok, :skipped, person}

  defp write_person(%Person{}, _id, _attrs, _opts), do: {:error, :conflict}

  # Someone imported earlier may have changed their email since.
  defp write_person(nil, id, attrs, opts),
    do: Person |> Repo.get(id) |> insert_person(id, attrs, opts)

  defp insert_person(%Person{origin: :local} = person, _id, _attrs, _opts),
    do: {:ok, :skipped, person}

  defp insert_person(%Person{}, _id, _attrs, _opts), do: {:error, :conflict}

  defp insert_person(nil, id, attrs, opts) do
    id
    |> Person.import_changeset(attrs, opts)
    |> Repo.insert()
    |> attach_avatar(attrs["avatar"])
  end

  defp attach_avatar({:ok, person}, nil), do: {:ok, :created, person}

  # Waffle checks the avatar once the person has an id. A person whose
  # avatar is refused is removed, so a re-run can retry.
  defp attach_avatar({:ok, person}, avatar) do
    person
    |> Person.avatar_changeset(%{avatar: avatar})
    |> Repo.update()
    |> avatar_attached(person)
  end

  defp attach_avatar(error, _avatar), do: error

  defp avatar_attached({:ok, person}, _new), do: {:ok, :created, person}

  defp avatar_attached(error, new) do
    Repo.delete!(new)
    error
  end

  @doc """
  Creates or replaces a checkin, post, or note. Besides the entry's own
  fields, `attrs` names what it refers to, by id: `"place_id"` for a
  checkin's place, `"place_ids"` for a post's places, `"image_ids"` for its
  photos in order, and a note's `"author_id"` and `"in_reply_to_id"`. Each
  must already exist, places as local ones, photos as the owner's, authors
  as local people, and parents as live local entries; the first that doesn't
  is returned as `{:error, {:missing, :place | :image | :person | :entry, id}}`.
  A note joins its parent's thread and visibility, and takes no tags,
  places, or photos (`{:error, {:not_for_notes, field}}`). Overwriting a
  note can't change its author (`{:error, :conflict}`).

  `url_fn` gets the entry's `:id`, `:type`, `:name`, and `:published_at_local`,
  plus `:place` (a checkin's place, otherwise `nil`).

  `"tags"`, a list of names, sets the entry's tags exactly: each becomes the
  owner's tag with the same hashtag or slug, created if need be. Names
  sharing a slug or hashtag count once toward the limit. Without `"tags"`,
  the entry's tags are left as they are. Like any import, a tag change isn't
  delivered, so copies already federated keep their old tags.

  Replacing an entry replaces its photos and places but never changes the
  places themselves. Photos it no longer shows are deleted unless another
  entry shows them.
  """
  def put_entry(%Scope{role: :owner} = scope, id, attrs, opts) do
    with :ok <- valid_id(id),
         {:ok, type} <- entry_type(attrs["type"]),
         :ok <- fields_for(type, attrs),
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
  defp entry_type("note"), do: {:ok, :note}
  defp entry_type(_type), do: {:error, :invalid_type}

  @not_for_notes ~w(tags place_ids image_ids)

  defp fields_for(:note, attrs),
    do: @not_for_notes |> Enum.find(&Map.has_key?(attrs, &1)) |> field_for_note()

  defp fields_for(_type, _attrs), do: :ok

  defp field_for_note(nil), do: :ok
  defp field_for_note(field), do: {:error, {:not_for_notes, field}}

  defp tag_names(nil), do: {:ok, :keep}
  defp tag_names(names), do: References.tag_names(names)

  defp entry_owned?(
         %Entry{origin: :local, author_uri: uri, type: type},
         %Scope{person: %{uri: uri}},
         type
       ),
       do: true

  # Notes have many authors; a local one may be replaced, keeping its author.
  defp entry_owned?(%Entry{origin: :local, type: :note}, _scope, :note), do: true
  defp entry_owned?(_entry, _scope, _type), do: false

  defp entry_refs(:checkin, attrs, scope) do
    with {:ok, place} <- References.place(attrs["place_id"]),
         {:ok, images} <- References.images(attrs["image_ids"], scope) do
      {:ok, %{place: place, places: [], images: images}}
    end
  end

  defp entry_refs(:post, attrs, scope) do
    with {:ok, places} <- References.places(attrs["place_ids"]),
         {:ok, images} <- References.images(attrs["image_ids"], scope) do
      {:ok, %{place: nil, places: places, images: images}}
    end
  end

  defp entry_refs(:note, attrs, _scope) do
    with {:ok, author} <- References.person(attrs["author_id"]),
         {:ok, parent} <- References.live_entry(attrs["in_reply_to_id"]) do
      {:ok, %{place: nil, places: [], images: [], author: author, parent: parent}}
    end
  end

  defp write_entry(:overwrite, %Entry{tombstoned_at: %DateTime{}}, _write),
    do: {:error, :conflict}

  defp write_entry(action, entry, write) when action in [:insert, :overwrite] do
    Repo.transact(fn ->
      with {:ok, refs} <- entry_refs(write.type, write.attrs, write.scope) do
        {:ok, persist_entry(action, entry, Map.put(write, :refs, refs))}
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

  # An import may rewrite a note, but never put words in someone else's mouth.
  defp persist_entry(:overwrite, %Entry{type: :note, author_uri: uri}, %{refs: %{author: author}})
       when author.uri != uri,
       do: Repo.rollback(:conflict)

  defp persist_entry(:overwrite, entry, write),
    do: save_entry(entry, write, &Repo.update/1, :overwritten)

  defp save_entry(entry, write, persist, status) do
    entry
    |> entry_changeset(write.type, write.attrs)
    |> put_reply_refs(write.refs)
    |> put_place_uri(write.refs.place)
    |> put_entry_url(write.refs.place, Keyword.fetch!(write.opts, :url_fn))
    |> persist.()
    |> attach_refs(write.refs, status)
    |> retag(write)
  end

  defp entry_changeset(entry, :checkin, attrs), do: Entry.import_checkin_changeset(entry, attrs)
  defp entry_changeset(entry, :post, attrs), do: Entry.import_post_changeset(entry, attrs)
  defp entry_changeset(entry, :note, attrs), do: Entry.import_note_changeset(entry, attrs)

  # A note joins its parent's thread and audience, as `Entries.Notes.create_reply/6` does.
  defp put_reply_refs(changeset, %{author: author, parent: parent}) do
    Ecto.Changeset.change(changeset,
      author_uri: author.uri,
      in_reply_to_uri: parent.uri,
      context: parent.context || parent.in_reply_to_uri,
      visibility: parent.visibility
    )
  end

  defp put_reply_refs(changeset, _refs), do: changeset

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
    dropped = Media.replace_entry_images(entry.id, Enum.map(refs.images, & &1.id))
    replace_places(entry, refs.places)
    {status, entry, dropped}
  end

  defp attach_refs({:error, changeset}, _refs, _status), do: Repo.rollback(changeset)

  defp retag(result, %{tags: :keep}), do: result

  defp retag({_status, entry, _dropped} = result, write) do
    uri_fn = Keyword.fetch!(write.opts, :tag_uri_fn)
    tag_ids = Enum.map(write.tags, &own_tag(write.scope, &1, uri_fn).id)
    Tags.set_entry_tags(entry, tag_ids)
    result
  end

  # Names are checked and every local tag write holds the author's tag
  # lock, so creating can't fail.
  defp own_tag(scope, name, uri_fn) do
    {:ok, tag} = Tags.find_or_create_tag(scope, name, uri_fn)
    tag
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
