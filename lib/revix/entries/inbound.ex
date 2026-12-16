defmodule Revix.Entries.Inbound do
  @moduledoc """
  Notes and checkins received from other servers over ActivityPub: creating,
  updating, and deleting them on behalf of their remote author.
  """
  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry
  alias Revix.EntryPlaces
  alias Revix.Federation.SafeHttp
  alias Revix.Media
  alias Revix.Places
  alias Revix.Repo
  alias Revix.Workers.InboundNoteHelpers
  alias Revix.Workers.LocalUriResolver
  import Revix.Entries.Events

  # Attachments download one after another, inside an owner's fetch too, so a
  # slow image server gets the same bound as an ActivityPub object.
  @attachment_timeout 10_000
  # The size a local upload may be.
  @attachment_max_bytes 20_000_000

  @doc """
  Stores an ActivityPub note by `actor_uri` as a remote entry, whether it was
  delivered to the inbox or fetched by the owner. One location plus a
  `startTime` makes it a checkin; otherwise it's a note, with its locations,
  image attachments and linked hashtags imported alongside.

  Options:
    * `:fetched_at` — when the owner fetched it (nil for delivered notes)
    * `:broadcast_feed` — also announce it on the home feed topic (default true)

  A note already stored under the same URI is returned as is.
  """
  def import_note(note, actor_uri, opts \\ []) do
    note = LocalUriResolver.normalize_note(note)
    attrs = InboundNoteHelpers.extract_note_attrs(note, actor_uri)
    locations = InboundNoteHelpers.extract_locations(note)
    {create_fn, attrs} = resolve_entry_type(note, attrs, locations)

    attrs
    |> create_fn.(Keyword.take(opts, [:fetched_at]))
    |> imported(note, locations, opts)
  end

  @doc """
  Applies an ActivityPub Update of a note by `actor_uri`: a stored note is
  updated and gets its locations, attachments and hashtags imported again; a
  note not stored yet is imported as `import_note/3` would (`opts` apply only
  then). `note` should already be normalized
  (`LocalUriResolver.normalize_note/1`), as the inbox worker does before its
  acceptance check. Returns `{:error, :not_owner}` for someone else's note and
  `{:error, :not_remote}` for a local one.
  """
  def update_note(note, actor_uri, opts \\ []) do
    note["id"]
    |> Revix.Entries.get_entry_by_uri()
    |> update_or_import(note, actor_uri, opts)
  end

  defp update_or_import({:error, :not_found}, note, actor_uri, opts),
    do: import_note(note, actor_uri, opts)

  defp update_or_import({:ok, _entry}, note, actor_uri, _opts) do
    attrs = InboundNoteHelpers.extract_note_attrs(note, actor_uri)

    with {:ok, entry} <- update_inbound_note(note["id"], actor_uri, attrs) do
      import_extras(entry, note, InboundNoteHelpers.extract_locations(note))
      {:ok, entry}
    end
  end

  defp imported({:ok, entry}, note, locations, opts) do
    import_extras(entry, note, locations)
    broadcast_note(entry, Keyword.get(opts, :broadcast_feed, true))
    {:ok, entry}
  end

  defp imported(
         {:error, %Ecto.Changeset{errors: [{:uri, {"has already been taken", _}} | _]}},
         note,
         _locations,
         _opts
       ),
       do: Revix.Entries.get_entry_by_uri(note["id"])

  defp imported(error, _note, _locations, _opts), do: error

  defp import_extras(entry, note, locations) do
    import_locations(entry, locations)
    import_attachments(entry, InboundNoteHelpers.extract_attachments(note))
    Revix.Tags.sync_remote_entry_tags(entry, InboundNoteHelpers.extract_tags(note))
  end

  defp resolve_entry_type(note, attrs, [loc]) do
    note["startTime"]
    |> checkin_attrs(loc, attrs)
    |> entry_type_for(attrs)
  end

  defp resolve_entry_type(_note, attrs, _locations), do: {&create_inbound_note/2, attrs}

  defp checkin_attrs(start_time, loc, attrs) when is_binary(start_time) do
    with place_attrs when is_map(place_attrs) <- InboundNoteHelpers.extract_place_attrs(loc),
         {:ok, place} <- Places.upsert_remote_place(place_attrs) do
      starts_at = InboundNoteHelpers.parse_datetime(start_time)
      {:ok, Map.merge(attrs, %{place_uri: place.uri, starts_at_utc: starts_at})}
    end
  end

  defp checkin_attrs(_start_time, _loc, _attrs), do: :not_checkin

  defp entry_type_for({:ok, checkin_attrs}, _attrs),
    do: {&create_inbound_checkin/2, checkin_attrs}

  defp entry_type_for(_not_checkin, attrs), do: {&create_inbound_note/2, attrs}

  defp import_locations(%Entry{type: :checkin}, _locations), do: :ok

  defp import_locations(%Entry{} = entry, locations) do
    Enum.each(locations, fn loc ->
      with place_attrs when not is_nil(place_attrs) <-
             InboundNoteHelpers.extract_place_attrs(loc),
           {:ok, place} <- Places.upsert_remote_place(place_attrs) do
        EntryPlaces.add_place(entry.uri, place.uri)
      end
    end)
  end

  defp import_attachments(%Entry{} = entry, attachments) do
    attachments
    |> Enum.with_index()
    |> Enum.each(fn {att, position} -> import_attachment(entry, att, position) end)
  end

  defp import_attachment(entry, att, position) do
    with {:ok, %{status: 200, body: body}} <-
           SafeHttp.get(att["url"],
             retry: false,
             decode_body: false,
             max_body: @attachment_max_bytes,
             receive_timeout: @attachment_timeout,
             stub: :inbound_attachment_req_plug
           ),
         type when type in [:jpeg, :gif, :png, :webp] <- ExImageInfo.seems?(body),
         {:ok, image} <-
           Media.create_image(%{
             file: %{filename: "attachment.#{image_ext(type)}", binary: body},
             author_uri: entry.author_uri,
             content_type: image_mime(type),
             alt: att["name"],
             caption: att["summary"]
           }) do
      Media.attach_image_to_entry(entry.id, image.id, position)
    end
  end

  defp image_ext(:jpeg), do: "jpg"
  defp image_ext(type), do: to_string(type)

  defp image_mime(:jpeg), do: "image/jpeg"
  defp image_mime(type), do: "image/#{type}"

  # A note with no context still reaches the thread it hangs off (or its own,
  # as a root) and the home feed, where followers of its author see it.
  defp broadcast_note(note, feed?) do
    Conversations.broadcast_to_conversation(note, {:note_created, note})
    broadcast_feed(note, feed?)
  end

  defp broadcast_feed(note, true),
    do: Phoenix.PubSub.broadcast(Revix.PubSub, "feed", {:note_created, note})

  defp broadcast_feed(_note, false), do: :ok

  def create_inbound_note(attrs, fields \\ []) do
    %Entry{type: :note, origin: :remote}
    |> struct(fields)
    |> Entry.inbound_note_changeset(attrs)
    |> Repo.insert()
    |> tap_ok(fn note -> notifications().notify_reply(note) end)
  end

  def create_inbound_checkin(attrs, fields \\ []) do
    %Entry{type: :checkin, origin: :remote}
    |> struct(fields)
    |> Entry.inbound_note_changeset(attrs)
    |> Repo.insert()
  end

  def update_inbound_note(uri, actor_uri, attrs) when is_binary(uri) and is_binary(actor_uri) do
    case Revix.Entries.get_entry_by_uri(uri) do
      {:ok, %Entry{origin: :remote, author_uri: ^actor_uri} = entry} ->
        entry
        |> Entry.inbound_note_changeset(attrs)
        |> Repo.update()
        |> tap_ok(&Conversations.broadcast_to_conversation(&1, {:note_updated, &1}))

      {:ok, %Entry{origin: :remote}} ->
        {:error, :not_owner}

      {:error, :not_found} ->
        create_inbound_note(attrs)
        |> tap_ok(&Conversations.broadcast_to_conversation(&1, {:note_created, &1}))

      {:ok, %Entry{origin: :local}} ->
        {:error, :not_remote}
    end
  end

  def delete_inbound_note(uri, actor_uri) when is_binary(uri) and is_binary(actor_uri) do
    uri
    |> Revix.Entries.get_entry_by_uri()
    |> delete_own_inbound_note(actor_uri)
  end

  defp delete_own_inbound_note(
         {:ok, %Entry{origin: :remote, author_uri: actor_uri} = entry},
         actor_uri
       ) do
    with {:ok, deleted} <- Repo.delete(entry) do
      Conversations.broadcast_to_conversation(deleted, {:note_deleted, deleted.id})
      notifications().retract_entry_notifications([deleted.uri])
      {:ok, deleted}
    end
  end

  # Missing, local, or someone else's: nothing for this actor to delete.
  defp delete_own_inbound_note(_lookup, _actor_uri), do: :ok
end
