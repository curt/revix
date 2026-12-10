defmodule Revix.EntryRevisions do
  @moduledoc """
  Owns the revision history of published local entries: numbered snapshots of
  their text, times, places, tags and companions, one per change.
  """

  import Ecto.Query

  alias Revix.Entries.Entry
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.EntryRevisions.EntryRevision
  alias Revix.People
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Tags.EntryTag
  alias Revix.Tags.Tag

  @fields ~w(name content content_html summary published_tz starts_at_local starts_tz place_uri)a

  @doc """
  The entry's current state as stored: string keys, JSON-ready values, lists
  sorted so equal states compare equal.
  """
  def snapshot(%Entry{} = entry) do
    entry
    |> Map.take(@fields)
    |> Map.update!(:starts_at_local, &to_minute/1)
    |> Map.merge(%{
      places: entry_places(entry.uri),
      tags: entry_tags(entry.id),
      companions: companions(entry.uri)
    })
    |> Jason.encode!()
    |> Jason.decode!()
  end

  @doc """
  Stores the entry's state as its next revision. Returns `:unchanged` when it
  matches the latest one, `:skipped` for anything but a published, live, local
  checkin or post.
  """
  def record(
        %Entry{type: type, origin: :local, published_at_utc: %DateTime{}, tombstoned_at: nil} =
          entry
      )
      when type in [:checkin, :post],
      do: entry |> latest() |> record_if_changed(entry, snapshot(entry))

  def record(%Entry{}), do: :skipped

  @doc "Records the entry with `uri`, if any; see `record/1`."
  def record_uri(uri) do
    case Repo.get_by(Entry, uri: uri) do
      %Entry{} = entry -> record(entry)
      nil -> :skipped
    end
  end

  @doc "The entry's revisions, newest first."
  def list(%Entry{id: id}),
    do: Repo.all(from r in EntryRevision, where: r.entry_id == ^id, order_by: [desc: r.number])

  @changes [
    name: ~w(name),
    content: ~w(content content_html summary),
    time: ~w(starts_at_local starts_tz published_tz),
    place: ~w(place_uri),
    places: ~w(places),
    tags: ~w(tags),
    companions: ~w(companions)
  ]

  @doc """
  The entry's revisions, newest first, as maps with the revision's `:number`,
  `:inserted_at` and `:snapshot`, its `:place`, `:places`, `:tags` and
  `:companions` loaded (missing ones dropped), and `:changes`: which of
  #{inspect(Keyword.keys(@changes))} differ from the revision before.
  """
  def history(%Entry{} = entry) do
    revisions = list(entry)
    lookup = lookup(revisions)

    revisions
    |> Enum.zip(Enum.drop(revisions, 1) ++ [nil])
    |> Enum.map(fn {revision, previous} -> describe(revision, previous, lookup) end)
  end

  @doc "When the entry was last edited after publishing, or `nil` if never."
  def edited_at(%Entry{} = entry), do: entry |> latest() |> edited_at_of()

  defp edited_at_of(%EntryRevision{number: number, inserted_at: at}) when number > 1, do: at
  defp edited_at_of(_revision), do: nil

  def count(%Entry{id: id}),
    do: Repo.aggregate(from(r in EntryRevision, where: r.entry_id == ^id), :count)

  defp describe(%EntryRevision{snapshot: snapshot} = revision, previous, lookup) do
    %{
      number: revision.number,
      inserted_at: revision.inserted_at,
      snapshot: snapshot,
      changes: changes(snapshot, previous),
      place: Map.get(lookup.places, snapshot["place_uri"]),
      places: pick(lookup.places, snapshot["places"]),
      tags: lookup.tags |> pick(snapshot["tags"]) |> Enum.sort_by(& &1.name),
      companions: pick(lookup.people, snapshot["companions"])
    }
  end

  defp changes(_snapshot, nil), do: []

  defp changes(snapshot, %EntryRevision{snapshot: before}) do
    for {change, keys} <- @changes,
        Map.take(snapshot, keys) != Map.take(before, keys),
        do: change
  end

  defp lookup(revisions) do
    snapshots = Enum.map(revisions, & &1.snapshot)
    place_uris = Enum.flat_map(snapshots, &[&1["place_uri"] | &1["places"]])

    %{
      places: by(Repo.all(from p in Place, where: p.uri in ^place_uris), :uri),
      tags: by(Repo.all(from t in Tag, where: t.id in ^collect(snapshots, "tags")), :id),
      people: People.get_people_by_uris(collect(snapshots, "companions"))
    }
  end

  defp collect(snapshots, key), do: Enum.flat_map(snapshots, & &1[key])
  defp by(records, key), do: Map.new(records, &{Map.fetch!(&1, key), &1})
  defp pick(records, keys), do: Enum.flat_map(keys, &List.wrap(records[&1]))

  defp latest(%Entry{id: id}) do
    Repo.one(
      from r in EntryRevision, where: r.entry_id == ^id, order_by: [desc: r.number], limit: 1
    )
  end

  defp record_if_changed(%EntryRevision{snapshot: same}, _entry, same), do: :unchanged

  defp record_if_changed(previous, entry, snapshot) do
    Repo.insert(%EntryRevision{
      entry_id: entry.id,
      number: next_number(previous),
      snapshot: snapshot
    })
  end

  defp next_number(nil), do: 1
  defp next_number(%EntryRevision{number: n}), do: n + 1

  defp entry_places(uri),
    do:
      Repo.all(from p in EntryPlace, where: p.entry_uri == ^uri, select: p.place_uri)
      |> Enum.sort()

  defp entry_tags(id),
    do: Repo.all(from t in EntryTag, where: t.entry_id == ^id, select: t.tag_id) |> Enum.sort()

  defp companions(uri) do
    Repo.all(
      from p in EntryPerson,
        where: p.entry_uri == ^uri and p.type == :companion,
        select: p.person_uri
    )
    |> Enum.sort()
  end

  # Edit forms keep minutes only; seconds would show as a change nobody made.
  defp to_minute(nil), do: nil
  defp to_minute(%NaiveDateTime{} = local), do: %{local | second: 0}
end
