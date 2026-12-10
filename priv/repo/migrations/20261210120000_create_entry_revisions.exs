defmodule Revix.Repo.Migrations.CreateEntryRevisions do
  use Ecto.Migration

  import Ecto.Query

  @fields ~w(name content content_html summary published_tz starts_at_local starts_tz place_uri)a

  def up do
    create table(:entry_revisions, primary_key: false) do
      add :id, :char, primary_key: true, null: false, size: 11

      add :entry_id, references(:entries, type: :char, on_delete: :delete_all),
        null: false,
        size: 11

      add :number, :integer, null: false
      add :snapshot, :map, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:entry_revisions, [:entry_id, :number])
    flush()
    backfill(repo())
  end

  def down, do: drop(table(:entry_revisions))

  # Revision 1 of each published, live, local checkin and post, shaped like
  # `Revix.EntryRevisions.snapshot/1`, so the first edit has a baseline.
  @doc false
  def backfill(repo) do
    now = DateTime.utc_now(:second)

    repo.all(
      from(e in "entries",
        where: e.type in ["checkin", "post"] and e.origin == "local",
        where: not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at),
        select: map(e, ^[:id, :uri | @fields])
      )
    )
    |> Enum.map(&revision(repo, &1, now))
    |> Enum.chunk_every(1000)
    |> Enum.each(&repo.insert_all("entry_revisions", &1))
  end

  defp revision(repo, entry, now) do
    snapshot =
      entry
      |> Map.take(@fields)
      |> Map.update!(:starts_at_local, &to_minute/1)
      |> Map.merge(%{
        places: sorted(repo, "entry_places", :entry_uri, entry.uri, :place_uri),
        tags: sorted(repo, "entry_tags", :entry_id, entry.id, :tag_id),
        companions: sorted(repo, "entry_people", :entry_uri, entry.uri, :person_uri)
      })
      |> Jason.encode!()
      |> Jason.decode!()

    %{
      id: Revix.Ecto.Base58Id.autogenerate(),
      entry_id: entry.id,
      number: 1,
      snapshot: snapshot,
      inserted_at: now
    }
  end

  # entry_people holds only companions so far.
  defp sorted(repo, table, key, value, column) do
    repo.all(from(r in table, where: field(r, ^key) == ^value, select: field(r, ^column)))
    |> Enum.sort()
  end

  # Edit forms keep minutes only; seconds would show as a change nobody made.
  defp to_minute(nil), do: nil
  defp to_minute(%NaiveDateTime{} = local), do: %{local | second: 0}
end
