defmodule Revix.Traces do
  @moduledoc """
  GPS traces: uploading, normalizing, and storing GPX files, and relating
  traces to places (through their waypoints) and to entries. The `gpx_trace`
  library reads, normalizes and writes the GPX.

  Only owners and contributors may upload traces, and only a trace's author
  (while still a contributor or owner) may change or delete it or link its
  waypoints to places.
  """
  import Ecto.Query

  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.People.Scope
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Traces.{EntryTrace, Trace, Waypoint}
  alias Revix.Uploaders.Gpx, as: GpxUploader
  alias Revix.Uploaders.Validation

  @stored_files ["raw.gpx", "trace.gpx"]

  # `assets/js/gpx_layer.js` reads waypoint ids from this namespace.
  @gpx_options [creator: "Revix", extension: {"revix", "urn:revix:gpx:1"}]

  ## Creating

  @doc """
  Normalizes an uploaded GPX file and stores both the upload and the
  normalized GPX, recording the trace and its waypoints.

  `attrs` may hold a `"name"` (defaulting to the file's metadata name, then
  its file name) and the uploader's IANA `"timezone"` (defaulting to UTC).
  """
  def create_trace(scope, %{path: path, filename: filename}, attrs) do
    with :ok <- authorize_upload(Scope.contributor?(scope)),
         :ok <- validate_upload(path, filename),
         {:ok, gpx} <- GpxTrace.parse_file(path) do
      normalized = gpx |> GpxTrace.normalize() |> with_waypoint_ids()

      %Trace{id: Base58Id.autogenerate()}
      |> Trace.create_changeset(trace_attrs(scope, gpx, normalized, filename, attrs))
      |> insert_trace(path, normalized)
    end
  end

  # Ids are chosen before the GPX is written, so the file can carry them.
  defp with_waypoint_ids(gpx) do
    %{gpx | waypoints: Enum.map(gpx.waypoints, &%{&1 | id: Base58Id.autogenerate()})}
  end

  defp authorize_upload(true), do: :ok
  defp authorize_upload(false), do: {:error, :unauthorized}

  defp validate_upload(path, filename),
    do: %{path: path, file_name: filename} |> Validation.validate_gpx() |> valid_upload()

  defp valid_upload(:ok), do: :ok
  defp valid_upload({:error, _}), do: {:error, :invalid_file_type}

  defp trace_attrs(scope, gpx, normalized, filename, attrs) do
    summary = summarize(normalized, gpx)
    tz = attrs |> Map.get("timezone") |> blank_to_nil() || "Etc/UTC"
    starts_at = DateTime.truncate(summary.starts_at, :second)
    ends_at = DateTime.truncate(summary.ends_at, :second)

    %{
      author_uri: scope.person.uri,
      name: trace_name(attrs, gpx, filename),
      original_filename: filename,
      distance_meters: summary.distance_meters,
      starts_at_utc: starts_at,
      starts_at_local: local_time(starts_at, tz),
      starts_tz: tz,
      ends_at_utc: ends_at,
      ends_at_local: local_time(ends_at, tz),
      ends_tz: tz
    }
  end

  # Normalizing drops the points of stops, and a trace may begin or end with
  # one, or be nothing else, so its times come from the parsed file.
  defp summarize(normalized, gpx) do
    %{GpxTrace.summarize(gpx) | distance_meters: GpxTrace.summarize(normalized).distance_meters}
  end

  defp trace_name(attrs, gpx, filename) do
    blank_to_nil(Map.get(attrs, "name")) || gpx.name || Path.rootname(filename)
  end

  # An unknown zone falls back to UTC here; the changeset reports the zone.
  defp local_time(utc, tz), do: utc |> DateTime.shift_zone(tz) |> naive_local(utc)

  defp naive_local({:ok, local}, _utc), do: DateTime.to_naive(local)
  defp naive_local({:error, _}, utc), do: DateTime.to_naive(utc)

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(text), do: text |> String.trim() |> empty_to_nil()

  defp empty_to_nil(""), do: nil
  defp empty_to_nil(text), do: text

  defp insert_trace(%Ecto.Changeset{valid?: false} = changeset, _path, _normalized),
    do: {:error, changeset}

  defp insert_trace(changeset, path, normalized) do
    dir = Path.join(System.tmp_dir!(), "trace_#{changeset.data.id}")
    File.mkdir_p!(dir)

    try do
      raw = Path.join(dir, "raw.gpx")
      File.cp!(path, raw)
      file = Path.join(dir, "trace.gpx")
      :ok = GpxTrace.write_file(normalized, file, @gpx_options)

      changeset
      |> Trace.attachments_changeset(%{raw_file: upload(raw), file: upload(file)})
      |> insert_with_waypoints(normalized.waypoints)
      |> cleanup_on_error(changeset.data)
    after
      File.rm_rf(dir)
    end
  end

  defp upload(path),
    do: %Plug.Upload{
      path: path,
      filename: Path.basename(path),
      content_type: "application/gpx+xml"
    }

  defp insert_with_waypoints(changeset, waypoints) do
    Repo.transact(fn ->
      with {:ok, trace} <- Repo.insert(changeset) do
        Repo.insert_all(Waypoint, waypoint_rows(trace, Enum.map(waypoints, &new_waypoint/1)))
        {:ok, Repo.preload(trace, waypoints: :place)}
      end
    end)
  end

  defp cleanup_on_error({:ok, _trace} = result, _data), do: result

  defp cleanup_on_error({:error, _} = error, data) do
    delete_files(data)
    error
  end

  defp waypoint_rows(trace, waypoints) do
    now = DateTime.utc_now(:second)

    waypoints
    |> Enum.with_index()
    |> Enum.map(fn {waypoint, position} ->
      %{
        id: waypoint.id,
        trace_id: trace.id,
        kind: waypoint.kind,
        name: waypoint.name,
        coordinates: waypoint.coordinates,
        ele: waypoint.ele,
        time_utc: waypoint.time_utc,
        end_time_utc: waypoint.end_time_utc,
        place_uri: waypoint.place_uri,
        position: position,
        inserted_at: waypoint.inserted_at || now,
        updated_at: now
      }
    end)
  end

  # A stored waypoint for one the processor found, keeping the id it was given.
  defp new_waypoint(found) do
    refreshed(
      %Waypoint{id: found.id || Base58Id.autogenerate(), name: found.name},
      found
    )
  end

  # Takes the processor's position, elevation, and times, keeping the row's
  # id, name, and place link.
  defp refreshed(%Waypoint{} = waypoint, found) do
    %{
      waypoint
      | kind: found.kind,
        coordinates: point(found.lon, found.lat),
        ele: found.ele,
        time_utc: truncate(found.time),
        end_time_utc: truncate(found.end_time)
    }
  end

  defp point(lon, lat), do: %Geo.Point{coordinates: {lon, lat}, srid: 4326}

  defp truncate(nil), do: nil
  defp truncate(time), do: DateTime.truncate(time, :second)

  ## Reading

  def get_trace(id) do
    Trace
    |> Repo.get(id)
    |> Repo.preload([:author, waypoints: :place])
    |> trace_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  defp trace_ok_or_not_found(%Trace{} = trace), do: {:ok, trace}
  defp trace_ok_or_not_found(nil), do: {:error, :not_found}

  def list_traces, do: Trace |> newest_first() |> preload(:author) |> Repo.all()

  @doc "Each trace's id and last change, newest first, without loading the rows."
  def list_trace_sitemap_entries do
    Trace |> newest_first() |> select([t], %{id: t.id, updated_at: t.updated_at}) |> Repo.all()
  end

  def list_traces_for_author(author_uri) do
    Trace |> where([t], t.author_uri == ^author_uri) |> newest_first() |> Repo.all()
  end

  @doc "Traces with a waypoint linked to `place`, each once, newest first."
  def list_traces_for_place(%Place{uri: uri}) do
    linked =
      from w in Waypoint, where: w.trace_id == parent_as(:trace).id and w.place_uri == ^uri

    from(t in Trace, as: :trace, where: exists(linked))
    |> newest_first()
    |> preload(:author)
    |> Repo.all()
  end

  def list_traces_for_entry(entry_id) do
    Repo.all(
      from t in Trace,
        join: et in EntryTrace,
        on: et.trace_id == t.id,
        where: et.entry_id == ^entry_id,
        order_by: [asc: et.position]
    )
  end

  @doc """
  The published, live, local entries `trace` is attached to that `scope` may
  see, newest first.
  """
  def list_entries_for_trace(%Trace{id: trace_id}, scope) do
    from(e in Entry,
      join: et in EntryTrace,
      on: et.entry_id == e.id,
      where: et.trace_id == ^trace_id and e.origin == :local,
      where: not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at),
      order_by: [desc: e.published_at_utc]
    )
    |> Revix.Entries.Query.audience(scope)
    |> Repo.all()
  end

  @doc "Every trace's waypoints, with their trace: newest trace first, each in position order."
  def list_waypoints do
    Repo.all(
      from w in Waypoint,
        join: t in assoc(w, :trace),
        order_by: [desc: t.starts_at_utc, asc: t.id, asc: w.position],
        preload: [trace: t]
    )
  end

  @doc "Preloads each trace's waypoints, in position order, with their places."
  def with_waypoint_places(traces), do: Repo.preload(traces, waypoints: :place)

  defp newest_first(query), do: order_by(query, [t], desc: t.starts_at_utc)

  ## Changing

  @doc "Whether `scope` may change `trace`: its author, while a contributor or owner."
  def can_edit?(%Scope{person: %{uri: uri}} = scope, %Trace{author_uri: uri}),
    do: Scope.contributor?(scope)

  def can_edit?(_scope, _trace), do: false

  def update_trace(scope, %Trace{} = trace, attrs) do
    with :ok <- authorize(scope, trace) do
      trace |> Trace.update_changeset(attrs) |> Repo.update()
    end
  end

  @doc "Deletes the trace, its waypoints and entry links, and its stored files."
  def delete_trace(scope, %Trace{} = trace) do
    with :ok <- authorize(scope, trace),
         {:ok, deleted} <- Repo.delete(trace) do
      delete_files(trace)
      {:ok, deleted}
    end
  end

  defp delete_files(%Trace{} = trace) do
    Enum.each(@stored_files, &GpxUploader.delete({&1, trace}))
  end

  def link_waypoint_place(scope, %Waypoint{} = waypoint, %Place{uri: uri}),
    do: set_waypoint_place(scope, waypoint, uri)

  def unlink_waypoint_place(scope, %Waypoint{} = waypoint),
    do: set_waypoint_place(scope, waypoint, nil)

  defp set_waypoint_place(scope, waypoint, place_uri) do
    with :ok <- authorize(scope, Repo.get!(Trace, waypoint.trace_id)) do
      waypoint |> Ecto.Changeset.change(place_uri: place_uri) |> Repo.update()
    end
  end

  @doc """
  Renames a waypoint and rewrites the normalized GPX with the new name. A
  blank name clears it, leaving the waypoint's kind to label it.
  """
  def rename_waypoint(scope, %Waypoint{} = waypoint, name) do
    change_waypoints(scope, waypoint, fn current, waypoints ->
      current
      |> Waypoint.name_changeset(%{name: name})
      |> Repo.update()
      |> renamed(waypoints)
    end)
  end

  defp renamed({:ok, renamed}, waypoints),
    do: {:ok, renamed, Enum.map(waypoints, &replace_waypoint(&1, renamed))}

  defp renamed({:error, changeset}, _waypoints), do: {:error, changeset}

  defp replace_waypoint(%Waypoint{id: id}, %Waypoint{id: id} = renamed), do: renamed
  defp replace_waypoint(waypoint, _renamed), do: waypoint

  @doc """
  Deletes a waypoint and rewrites the normalized GPX without it, so the map
  stops drawing it. The track itself is kept as stored.
  """
  def delete_waypoint(scope, %Waypoint{} = waypoint) do
    change_waypoints(scope, waypoint, fn current, waypoints ->
      {:ok, Repo.delete!(current), Enum.reject(waypoints, &(&1.id == current.id))}
    end)
  end

  # Changes one waypoint and rewrites the normalized GPX to match, keeping its
  # track as stored. The trace row is locked, so edits to one trace run one at
  # a time, and the waypoints are read under that lock rather than taken from
  # the caller. `change` gets the waypoint as it is now and all of the trace's
  # waypoints, and returns `{:ok, result, waypoints_to_write}`. The GPX is
  # stored last, so a failure anywhere before it leaves both the rows and the
  # file as they were.
  defp change_waypoints(scope, %Waypoint{id: id, trace_id: trace_id}, change) do
    Repo.transact(fn ->
      with {:ok, trace} <- locked_trace(trace_id),
           :ok <- authorize(scope, trace),
           {:ok, waypoint} <- trace.waypoints |> Enum.find(&(&1.id == id)) |> found(),
           {:ok, stored} <- read_stored(trace, "trace.gpx"),
           {:ok, gpx} <- GpxTrace.parse(stored, allow_no_tracks: true),
           {:ok, result, waypoints} <- change.(waypoint, trace.waypoints),
           :ok <- store_gpx(trace, %{gpx | waypoints: Enum.map(waypoints, &gpx_waypoint/1)}) do
        {:ok, result}
      end
    end)
  end

  defp locked_trace(id) do
    from(t in Trace, where: t.id == ^id, lock: "FOR UPDATE")
    |> Repo.one()
    |> Repo.preload(:waypoints)
    |> found()
  end

  defp found(nil), do: {:error, :not_found}
  defp found(record), do: {:ok, record}

  defp read_stored(trace, name), do: read_stored(storage(), trace, name)

  defp storage, do: Application.get_env(:waffle, :storage)

  defp read_stored(Waffle.Storage.S3, trace, name) do
    Application.get_env(:waffle, :bucket)
    |> ExAws.S3.get_object(stored_key(trace, name))
    |> ExAws.request()
    |> s3_body()
  end

  defp read_stored(_local, trace, name) do
    Application.get_env(:waffle, :storage_dir_prefix, "priv/waffle/public")
    |> Path.join(stored_key(trace, name))
    |> File.read()
  end

  defp s3_body({:ok, %{body: body}}), do: {:ok, body}
  defp s3_body({:error, reason}), do: {:error, reason}

  defp stored_key(trace, name),
    do: Path.join(GpxUploader.storage_dir(:original, {nil, trace}), name)

  defp gpx_waypoint(%Waypoint{} = waypoint) do
    {lat, lon} = Waypoint.lat_lon(waypoint)

    %GpxTrace.Waypoint{
      id: waypoint.id,
      name: waypoint.name,
      lat: lat,
      lon: lon,
      ele: waypoint.ele,
      time: waypoint.time_utc,
      end_time: waypoint.end_time_utc,
      kind: waypoint.kind
    }
  end

  # Touches the file's version first, so the new URL skips cached copies, then
  # stores the GPX over the old one.
  defp store_gpx(trace, gpx) do
    dir = Path.join(System.tmp_dir!(), "trace_#{trace.id}_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    try do
      file = Path.join(dir, "trace.gpx")
      :ok = GpxTrace.write_file(gpx, file, @gpx_options)

      with {:ok, trace} <- trace |> Trace.touch_file_changeset() |> Repo.update() do
        trace |> upload_gpx(file) |> stored()
      end
    after
      File.rm_rf(dir)
    end
  end

  defp upload_gpx(trace, file) do
    GpxUploader.store({upload(file), trace})
  rescue
    _ in [File.CopyError, File.Error] -> {:error, :storage_failed}
  end

  defp stored({:ok, _file_name}), do: :ok
  defp stored({:error, _reason}), do: {:error, :storage_failed}

  ## Reprocessing

  @doc """
  Runs the current processing on the trace's stored original GPX and
  refreshes the trace in place: its summary, its waypoints, and its
  normalized GPX. Name and time zone are kept.

  Each waypoint found is matched to a stored one of the same kind at the
  same second (or, untimed, at the same coordinates), which keeps its id, name, and
  place link. Stored waypoints left unmatched are dropped unless the author
  renamed them (or cleared the name) or linked a place; those are kept after
  the rest. The original GPX is read and processed before the trace row is
  locked. A waypoint
  the author deleted comes back if it is found again. Like waypoint edits,
  the trace row is locked and the GPX stored last, so a failure leaves the
  trace as it was.
  """
  def reprocess_trace(scope, %Trace{id: id}) do
    # The original never changes, so it is read and processed before the
    # trace is locked, keeping the transaction short.
    with {:ok, trace} <- Trace |> Repo.get(id) |> found(),
         :ok <- authorize(scope, trace),
         {:ok, raw} <- read_stored(trace, "raw.gpx"),
         {:ok, gpx} <- GpxTrace.parse(raw) do
      replace_processed(scope, id, gpx, GpxTrace.normalize(gpx))
    end
  end

  defp replace_processed(scope, id, gpx, normalized) do
    file_names = Enum.map(gpx.waypoints, & &1.name)

    Repo.transact(fn ->
      with {:ok, trace} <- locked_trace(id),
           :ok <- authorize(scope, trace),
           waypoints = reconcile_waypoints(normalized.waypoints, trace.waypoints, file_names),
           {:ok, updated} <-
             trace |> Trace.reprocess_changeset(summarize(normalized, gpx)) |> Repo.update(),
           :ok <- replace_waypoints(updated, waypoints),
           :ok <-
             store_gpx(updated, %{normalized | waypoints: Enum.map(waypoints, &gpx_waypoint/1)}) do
        {:ok, Trace |> Repo.get!(id) |> Repo.preload([:author, waypoints: :place])}
      end
    end)
  end

  defp reconcile_waypoints(found, stored, file_names) do
    {waypoints, unmatched} = Enum.map_reduce(found, stored, &match_waypoint/2)
    waypoints ++ Enum.filter(unmatched, &edited?(&1, file_names))
  end

  defp match_waypoint(found, stored) do
    stored |> Enum.find(&same_waypoint?(&1, found)) |> matched(found, stored)
  end

  defp matched(nil, found, stored), do: {new_waypoint(found), stored}

  defp matched(waypoint, found, stored),
    do: {refreshed(waypoint, found), List.delete(stored, waypoint)}

  defp same_waypoint?(%Waypoint{kind: kind} = waypoint, %{kind: kind} = found),
    do: stored_key(waypoint) == found_key(found)

  defp same_waypoint?(_waypoint, _found), do: false

  defp stored_key(%Waypoint{time_utc: nil} = waypoint), do: Waypoint.lat_lon(waypoint)

  defp stored_key(%Waypoint{time_utc: time}), do: time

  defp found_key(%{time: nil, lat: lat, lon: lon}), do: {lat, lon}
  defp found_key(%{time: time}), do: truncate(time)

  # Linked to a place, or named other than the file (for a marked waypoint)
  # or the processor (for the rest) named it. A cleared name is an edit.
  defp edited?(%Waypoint{place_uri: uri}, _file_names) when not is_nil(uri), do: true
  defp edited?(%Waypoint{kind: :marked, name: name}, file_names), do: name not in file_names

  defp edited?(%Waypoint{kind: kind, name: name}, _file_names),
    do: name != GpxTrace.default_name(kind)

  defp replace_waypoints(trace, waypoints) do
    Repo.delete_all(from w in Waypoint, where: w.trace_id == ^trace.id)
    Repo.insert_all(Waypoint, waypoint_rows(trace, waypoints))
    :ok
  end

  defp authorize(scope, trace), do: authorize_edit(can_edit?(scope, trace))

  defp authorize_edit(true), do: :ok
  defp authorize_edit(false), do: {:error, :unauthorized}

  ## Entries

  @doc "Links `trace` to `entry` once. Both must have the same author."
  def attach_trace_to_entry(%{author_uri: uri} = entry, %Trace{author_uri: uri} = trace, position) do
    EntryTrace
    |> Repo.get_by(entry_id: entry.id, trace_id: trace.id)
    |> attach_once(entry, trace, position)
  end

  def attach_trace_to_entry(_entry, _trace, _position), do: {:error, :unauthorized}

  defp attach_once(nil, entry, trace, position),
    do: Repo.insert(%EntryTrace{entry_id: entry.id, trace_id: trace.id, position: position})

  defp attach_once(%EntryTrace{} = existing, _entry, _trace, _position), do: {:ok, existing}

  def detach_trace_from_entry(entry, %Trace{} = trace) do
    Repo.delete_all(
      from et in EntryTrace, where: et.entry_id == ^entry.id and et.trace_id == ^trace.id
    )

    :ok
  end
end
