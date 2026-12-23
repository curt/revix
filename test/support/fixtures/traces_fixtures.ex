defmodule Revix.TracesFixtures do
  @moduledoc """
  Inserts trace rows directly, without storing GPX files, like
  `Revix.MediaFixtures.image_fixture/1`. Use `Revix.Traces.create_trace/3`
  when a test needs the files.
  """
  alias Revix.People.Scope
  alias Revix.Repo
  alias Revix.Traces.{EntryTrace, Trace, Waypoint}

  @walk Path.expand("traces/walk_with_stops.gpx", __DIR__)

  def walk_gpx_path, do: @walk

  @gap Path.expand("traces/walk_with_gap.gpx", __DIR__)

  @doc "A walk with four recorded pauses and one 57m36.5s recording gap."
  def gap_gpx_path, do: @gap

  @doc "A scope for a new person with the given role."
  def scope_fixture(role) do
    person = Revix.PeopleFixtures.person_fixture()
    %Scope{person: %{person | role: role}, role: role}
  end

  @doc "A plug-style upload of a copy of the fixture walk."
  def gpx_upload(filename \\ "walk.gpx", source \\ @walk) do
    path = Path.join(System.tmp_dir!(), "upload_#{Revix.Ecto.Base58Id.autogenerate()}.gpx")
    File.cp!(source, path)
    ExUnit.Callbacks.on_exit(fn -> File.rm(path) end)
    %Plug.Upload{path: path, filename: filename, content_type: "application/gpx+xml"}
  end

  @doc "Where stored traces go, one directory each."
  def traces_dir,
    do: Path.join(Application.fetch_env!(:waffle, :storage_dir_prefix), "uploads/traces")

  @doc """
  A setup callback that removes the trace directories a test stores, for tests
  that upload through a LiveView and so never hold the traces themselves.
  Compares the directory before and after, since the test's rows are gone by
  the time `on_exit` runs.
  """
  def cleanup_stored_traces(_context) do
    before = list_trace_dirs()

    ExUnit.Callbacks.on_exit(fn ->
      (list_trace_dirs() -- before) |> Enum.each(&File.rm_rf(Path.join(traces_dir(), &1)))
    end)

    :ok
  end

  defp list_trace_dirs do
    case File.ls(traces_dir()) do
      {:ok, dirs} -> dirs
      {:error, _} -> []
    end
  end

  @doc "Removes the GPX files a test stored for `trace`."
  def remove_trace_files(%Trace{id: id}) do
    File.rm_rf(Path.join(traces_dir(), id))
  end

  def trace_fixture(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()

    author_uri =
      Map.get_lazy(attrs, :author_uri, fn -> Revix.PeopleFixtures.person_fixture().uri end)

    stored = %{file_name: "trace.gpx", updated_at: ~U[2026-01-01 00:00:00Z]}

    {:ok, trace} =
      %Trace{}
      |> Ecto.Changeset.change(
        Map.merge(
          %{
            id: id,
            author_uri: author_uri,
            name: "Trace #{id}",
            raw_file: %{stored | file_name: "raw.gpx"},
            file: stored,
            distance_meters: 1234.5,
            starts_at_utc: ~U[2026-05-08 14:00:00Z],
            starts_at_local: ~N[2026-05-08 08:00:00],
            starts_tz: "America/Denver",
            ends_at_utc: ~U[2026-05-08 15:00:00Z],
            ends_at_local: ~N[2026-05-08 09:00:00],
            ends_tz: "America/Denver"
          },
          attrs
        )
      )
      |> Repo.insert()

    trace
  end

  def waypoint_fixture(%Trace{} = trace, attrs \\ %{}) do
    {lat, lon} = Map.get(attrs, :lat_lon, {40.0, -105.0})

    {:ok, waypoint} =
      %Waypoint{}
      |> Ecto.Changeset.change(
        Map.merge(
          %{
            id: Revix.Ecto.Base58Id.autogenerate(),
            trace_id: trace.id,
            kind: :stop,
            name: "Stop",
            coordinates: %Geo.Point{coordinates: {lon, lat}, srid: 4326},
            time_utc: ~U[2026-05-08 14:30:00Z],
            position: 0
          },
          Map.delete(attrs, :lat_lon)
        )
      )
      |> Repo.insert()

    waypoint
  end

  def entry_trace_fixture(entry, trace, position \\ 0) do
    {:ok, entry_trace} =
      %EntryTrace{}
      |> Ecto.Changeset.change(%{
        id: Revix.Ecto.Base58Id.autogenerate(),
        entry_id: entry.id,
        trace_id: trace.id,
        position: position
      })
      |> Repo.insert()

    entry_trace
  end
end
