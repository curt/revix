defmodule Revix.TracesTest do
  use Revix.DataCase

  alias Revix.Repo
  alias Revix.Traces
  alias Revix.Traces.{EntryTrace, Trace, Waypoint}

  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.TracesFixtures

  defp stored_path(trace, name),
    do: Path.join([traces_dir(), trace.id, name])

  defp create!(scope, attrs \\ %{"timezone" => "America/Denver"}, upload \\ gpx_upload()) do
    {:ok, trace} = Traces.create_trace(scope, upload, attrs)
    on_exit(fn -> remove_trace_files(trace) end)
    trace
  end

  defp stored_ids(trace) do
    ~r{<revix:id>([^<]+)</revix:id>}
    |> Regex.scan(File.read!(stored_path(trace, "trace.gpx")), capture: :all_but_first)
    |> List.flatten()
  end

  defp write_upload(contents, filename \\ "walk.gpx") do
    path = Path.join(System.tmp_dir!(), "upload_#{Revix.Ecto.Base58Id.autogenerate()}.gpx")
    File.write!(path, contents)
    on_exit(fn -> File.rm(path) end)
    %Plug.Upload{path: path, filename: filename, content_type: "application/gpx+xml"}
  end

  # Ten minutes in one place, drifting 2 m between fixes: the whole recording is a single stop, so the
  # normalized GPX has no trackpoints.
  defp stationary_upload do
    points =
      for i <- 0..60 do
        time = DateTime.add(~U[2026-05-08 14:00:00Z], i * 10)
        lat = Enum.at([40.0, 40.00002], rem(i, 2))
        ~s(<trkpt lat="#{lat}" lon="-105.0"><time>#{DateTime.to_iso8601(time)}</time></trkpt>)
      end

    write_upload(
      ~s(<?xml version="1.0"?><gpx version="1.1"><metadata><name>Bench</name></metadata><trk><trkseg>#{points}</trkseg></trk></gpx>)
    )
  end

  describe "a recording that begins and ends with a stop" do
    # Twenty minutes in one place, a ten-minute walk, then twenty minutes more.
    setup do
      rest = fn lat, from -> for i <- 0..120, do: {lat, from + i * 10} end
      walk = for i <- 1..59, do: {40.0 + i * 0.0001, 1200 + i * 10}

      points =
        for {lat, seconds} <- rest.(40.0, 0) ++ walk ++ rest.(40.006, 1800) do
          time = DateTime.add(~U[2026-05-08 14:00:00Z], seconds)
          ~s(<trkpt lat="#{lat}" lon="-105.0"><time>#{DateTime.to_iso8601(time)}</time></trkpt>)
        end

      upload =
        write_upload(
          ~s(<?xml version="1.0"?><gpx version="1.1"><trk><trkseg>#{points}</trkseg></trk></gpx>)
        )

      author = scope_fixture(:contributor)
      %{author: author, trace: create!(author, %{}, upload)}
    end

    test "is timed from its first fix to its last", %{trace: trace} do
      assert trace.starts_at_utc == ~U[2026-05-08 14:00:00Z]
      assert trace.ends_at_utc == ~U[2026-05-08 14:50:00Z]
      assert Enum.map(trace.waypoints, & &1.kind) == [:stop, :stop]
    end

    test "is timed the same when reprocessed", %{author: author, trace: trace} do
      changed =
        trace
        |> Ecto.Changeset.change(
          starts_at_utc: ~U[2026-05-08 14:20:00Z],
          ends_at_utc: ~U[2026-05-08 14:30:00Z]
        )
        |> Repo.update!()

      assert {:ok, reprocessed} = Traces.reprocess_trace(author, changed)
      assert reprocessed.starts_at_utc == ~U[2026-05-08 14:00:00Z]
      assert reprocessed.ends_at_utc == ~U[2026-05-08 14:50:00Z]
      assert reprocessed.distance_meters == trace.distance_meters
    end
  end

  describe "a recording that is all one stop" do
    setup do
      author = scope_fixture(:contributor)

      %{
        author: author,
        trace: create!(author, %{"timezone" => "America/Denver"}, stationary_upload())
      }
    end

    test "is stored with the recording's own times and no distance", %{trace: trace} do
      assert trace.starts_at_utc == ~U[2026-05-08 14:00:00Z]
      assert trace.ends_at_utc == ~U[2026-05-08 14:10:00Z]
      assert trace.starts_at_local == ~N[2026-05-08 08:00:00]
      assert trace.ends_at_local == ~N[2026-05-08 08:10:00]
      assert trace.distance_meters == 0.0
      assert [%Waypoint{kind: :stop}] = trace.waypoints
    end

    test "can be reprocessed", %{author: author, trace: trace} do
      trace
      |> Ecto.Changeset.change(starts_at_utc: ~U[2000-01-01 00:00:00Z], distance_meters: 5.0)
      |> Repo.update!()

      assert {:ok, reprocessed} = Traces.reprocess_trace(author, trace)
      assert reprocessed.starts_at_utc == ~U[2026-05-08 14:00:00Z]
      assert reprocessed.ends_at_utc == ~U[2026-05-08 14:10:00Z]
      assert reprocessed.distance_meters == 0.0
      assert Enum.map(reprocessed.waypoints, & &1.id) == Enum.map(trace.waypoints, & &1.id)
    end

    test "keeps its file's name when its waypoint is renamed", %{author: author, trace: trace} do
      [stop] = trace.waypoints

      assert {:ok, %Waypoint{name: "Lunch"}} = Traces.rename_waypoint(author, stop, "Lunch")

      stored = File.read!(stored_path(trace, "trace.gpx"))
      assert stored =~ "<metadata><name>Bench</name></metadata>"
      assert stored =~ "<name>Lunch</name>"
    end

    test "can lose its only waypoint", %{author: author, trace: trace} do
      [stop] = trace.waypoints

      assert {:ok, _} = Traces.delete_waypoint(author, stop)
      refute File.read!(stored_path(trace, "trace.gpx")) =~ "<wpt"
    end
  end

  describe "create_trace/3" do
    test "stores the raw and normalized GPX and records the trace" do
      scope = scope_fixture(:contributor)
      upload = gpx_upload("morning.gpx")
      raw = File.read!(upload.path)

      trace = create!(scope, %{"name" => "Morning", "timezone" => "America/Denver"}, upload)

      {:ok, parsed} = GpxTrace.parse_file(walk_gpx_path())
      normalized = GpxTrace.normalize(parsed)
      summary = GpxTrace.summarize(normalized)

      assert %Trace{
               author_uri: author_uri,
               name: "Morning",
               original_filename: "morning.gpx",
               starts_tz: "America/Denver",
               ends_tz: "America/Denver"
             } = trace

      assert author_uri == scope.person.uri
      assert trace.distance_meters == summary.distance_meters
      assert trace.starts_at_utc == ~U[2026-05-08 14:00:00Z]
      # The walk ends at a stop: this is its last fix, not the arrival there.
      assert trace.ends_at_utc == ~U[2026-05-08 17:07:40Z]
      assert trace.starts_at_local == ~N[2026-05-08 08:00:00]

      assert trace.ends_at_local ==
               trace.ends_at_utc |> DateTime.shift_zone!("America/Denver") |> DateTime.to_naive()

      assert File.read!(stored_path(trace, "raw.gpx")) == raw

      with_ids = Enum.zip_with(normalized.waypoints, trace.waypoints, &%{&1 | id: &2.id})

      assert File.read!(stored_path(trace, "trace.gpx")) ==
               %{normalized | waypoints: with_ids}
               |> GpxTrace.stream(creator: "Revix", extension: {"revix", "urn:revix:gpx:1"})
               |> Enum.join()

      assert Repo.get!(Trace, trace.id).file.file_name == "trace.gpx"
    end

    test "records the waypoints in order" do
      trace = create!(scope_fixture(:contributor))

      {:ok, parsed} = GpxTrace.parse_file(walk_gpx_path())
      expected = GpxTrace.normalize(parsed).waypoints

      waypoints =
        Repo.all(from w in Waypoint, where: w.trace_id == ^trace.id, order_by: w.position)

      assert Enum.map(waypoints, & &1.kind) == [:start, :marked, :stop, :stop, :stop, :gap, :gap]
      assert Enum.map(waypoints, & &1.position) == [0, 1, 2, 3, 4, 5, 6]
      assert Enum.map(waypoints, & &1.name) == Enum.map(expected, & &1.name)

      assert Enum.map(waypoints, & &1.coordinates.coordinates) ==
               Enum.map(expected, &{&1.lon, &1.lat})

      assert Enum.map(waypoints, & &1.ele) == Enum.map(expected, & &1.ele)

      assert Enum.map(waypoints, & &1.time_utc) ==
               Enum.map(expected, &DateTime.truncate(&1.time, :second))

      assert Enum.all?(waypoints, &is_nil(&1.place_uri))

      assert Enum.map(trace.waypoints, & &1.id) == Enum.map(waypoints, & &1.id)
    end

    test "keeps a marked waypoint without a time" do
      upload =
        write_upload(
          ~s(<?xml version="1.0"?><gpx version="1.1"><wpt lat="40.1018" lon="-105.0"><name>Gate</name></wpt><trk><trkseg><trkpt lat="40.1" lon="-105.0"><time>2026-05-08T14:00:00Z</time></trkpt></trkseg></trk></gpx>)
        )

      trace = create!(scope_fixture(:contributor), %{}, upload)

      assert [
               %Waypoint{name: "Start"},
               %Waypoint{name: "Gate", kind: :marked, time_utc: nil},
               %Waypoint{name: "End"}
             ] =
               trace.waypoints
    end

    test "the owner may upload" do
      assert %Trace{} = create!(scope_fixture(:owner))
    end

    test "names the trace after the file's metadata, then the file name" do
      assert %Trace{name: "Walk with stops"} =
               create!(scope_fixture(:contributor), %{"name" => "  "})

      bare =
        write_upload(
          ~s(<?xml version="1.0"?><gpx version="1.1"><trk><trkseg><trkpt lat="40.0" lon="-105.0"><time>2026-05-08T14:00:00Z</time></trkpt></trkseg></trk></gpx>),
          "evening stroll.gpx"
        )

      assert %Trace{name: "evening stroll"} = create!(scope_fixture(:contributor), %{}, bare)
    end

    test "uses UTC when no timezone is given" do
      trace = create!(scope_fixture(:contributor), %{})

      assert trace.starts_tz == "Etc/UTC"
      assert trace.starts_at_local == DateTime.to_naive(trace.starts_at_utc)
    end

    test "refuses an unknown timezone" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Traces.create_trace(scope_fixture(:contributor), gpx_upload(), %{
                 "timezone" => "Mars/Olympus"
               })

      assert %{starts_tz: ["is not a valid timezone"]} = errors_on(changeset)
      assert Repo.aggregate(Trace, :count) == 0
    end

    test "refuses people who are not contributors" do
      assert {:error, :unauthorized} =
               Traces.create_trace(scope_fixture(:user), gpx_upload(), %{})

      assert {:error, :unauthorized} = Traces.create_trace(nil, gpx_upload(), %{})
      assert Repo.aggregate(Trace, :count) == 0
    end

    test "refuses a file that is not GPX" do
      upload = gpx_upload("photo.gpx", Path.expand("../support/fixtures/test.jpg", __DIR__))

      assert {:error, :invalid_file_type} =
               Traces.create_trace(scope_fixture(:contributor), upload, %{})

      assert Repo.aggregate(Trace, :count) == 0
    end

    test "refuses a GPX file without timed trackpoints" do
      upload =
        write_upload(
          ~s(<?xml version="1.0"?><gpx version="1.1"><trk><trkseg><trkpt lat="40.0" lon="-105.0"/></trkseg></trk></gpx>)
        )

      assert {:error, :no_timed_trackpoints} =
               Traces.create_trace(scope_fixture(:contributor), upload, %{})
    end

    test "refuses malformed GPX" do
      upload = write_upload(~s(<?xml version="1.0"?><gpx version="1.1"><trk><trkseg>))

      assert {:error, :invalid_gpx} =
               Traces.create_trace(scope_fixture(:contributor), upload, %{})
    end

    test "removes stored files when the trace cannot be saved" do
      scope = scope_fixture(:contributor)
      before = File.ls(traces_dir()) |> elem_or_empty()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Traces.create_trace(scope, gpx_upload(), %{"name" => String.duplicate("x", 201)})

      assert %{name: [_]} = errors_on(changeset)
      assert File.ls(traces_dir()) |> elem_or_empty() == before
      assert Repo.aggregate(Trace, :count) == 0
    end
  end

  defp elem_or_empty({:ok, list}), do: Enum.sort(list)
  defp elem_or_empty({:error, _}), do: []

  describe "get_trace/1" do
    test "returns the trace with its waypoints in order and their places" do
      place = place_fixture()
      trace = trace_fixture()
      second = waypoint_fixture(trace, %{position: 1})
      first = waypoint_fixture(trace, %{position: 0, place_uri: place.uri})

      assert {:ok, %Trace{waypoints: [loaded_first, loaded_second]}} = Traces.get_trace(trace.id)
      assert {loaded_first.id, loaded_second.id} == {first.id, second.id}
      assert loaded_first.place.id == place.id
      assert loaded_second.place == nil
    end

    test "loads the trace's author" do
      scope = scope_fixture(:contributor)
      trace = trace_fixture(%{author_uri: scope.person.uri})

      assert {:ok, %Trace{author: author}} = Traces.get_trace(trace.id)
      assert author.uri == scope.person.uri
    end

    test "not found for an unknown or malformed id" do
      assert {:error, :not_found} = Traces.get_trace(Revix.Ecto.Base58Id.autogenerate())
      assert {:error, :not_found} = Traces.get_trace("not-an-id!")
    end
  end

  describe "listing" do
    test "list_traces/0 is newest first" do
      older = trace_fixture(%{starts_at_utc: ~U[2026-01-01 00:00:00Z]})
      newer = trace_fixture(%{starts_at_utc: ~U[2026-02-01 00:00:00Z]})

      assert Enum.map(Traces.list_traces(), & &1.id) == [newer.id, older.id]
    end

    test "list_traces/0 loads each trace's author" do
      trace = trace_fixture()

      assert [%Trace{author: %{uri: uri}}] = Traces.list_traces()
      assert uri == trace.author_uri
    end

    test "list_trace_sitemap_entries/0 gives each trace's id and updated_at, newest first" do
      older = trace_fixture(%{starts_at_utc: ~U[2026-01-01 00:00:00Z]})
      newer = trace_fixture(%{starts_at_utc: ~U[2026-02-01 00:00:00Z]})

      assert Traces.list_trace_sitemap_entries() == [
               %{id: newer.id, updated_at: newer.updated_at},
               %{id: older.id, updated_at: older.updated_at}
             ]
    end

    test "list_traces_for_author/1 keeps one author's traces, newest first" do
      scope = scope_fixture(:contributor)

      older =
        trace_fixture(%{author_uri: scope.person.uri, starts_at_utc: ~U[2026-01-01 00:00:00Z]})

      newer =
        trace_fixture(%{author_uri: scope.person.uri, starts_at_utc: ~U[2026-02-01 00:00:00Z]})

      _other = trace_fixture()

      assert Enum.map(Traces.list_traces_for_author(scope.person.uri), & &1.id) == [
               newer.id,
               older.id
             ]
    end

    test "list_traces_for_place/1 finds each trace once through its waypoints, newest first" do
      place = place_fixture()
      older = trace_fixture(%{starts_at_utc: ~U[2026-01-01 00:00:00Z]})
      newer = trace_fixture(%{starts_at_utc: ~U[2026-02-01 00:00:00Z]})
      unlinked = trace_fixture()

      waypoint_fixture(older, %{place_uri: place.uri})
      waypoint_fixture(newer, %{place_uri: place.uri, position: 0})
      waypoint_fixture(newer, %{place_uri: place.uri, position: 1})
      waypoint_fixture(unlinked)
      waypoint_fixture(unlinked, %{place_uri: place_fixture().uri})

      assert Enum.map(Traces.list_traces_for_place(place), & &1.id) == [newer.id, older.id]
    end

    test "list_traces_for_place/1 loads each trace's author" do
      place = place_fixture()
      trace = trace_fixture()
      waypoint_fixture(trace, %{place_uri: place.uri})

      assert [%Trace{author: %{uri: uri}}] = Traces.list_traces_for_place(place)
      assert uri == trace.author_uri
    end

    test "list_traces_for_entry/1 follows the entry's order" do
      post = post_fixture()
      first = trace_fixture(%{author_uri: post.author_uri})
      second = trace_fixture(%{author_uri: post.author_uri})
      entry_trace_fixture(post, second, 1)
      entry_trace_fixture(post, first, 0)
      entry_trace_fixture(post_fixture(), trace_fixture(), 0)

      assert Enum.map(Traces.list_traces_for_entry(post.id), & &1.id) == [first.id, second.id]
    end
  end

  describe "list_waypoints/0" do
    test "every trace's waypoints with their trace, newest trace first, then in position order" do
      newer = trace_fixture(%{starts_at_utc: ~U[2026-05-08 14:00:00Z]})
      older = trace_fixture(%{starts_at_utc: ~U[2026-01-01 14:00:00Z]})
      gate = waypoint_fixture(older, %{name: "Gate"})
      second = waypoint_fixture(newer, %{name: "Second", position: 1})
      first = waypoint_fixture(newer, %{name: "First", position: 0})

      waypoints = Traces.list_waypoints()

      assert Enum.map(waypoints, & &1.id) == [first.id, second.id, gate.id]
      assert Enum.map(waypoints, & &1.trace.id) == [newer.id, newer.id, older.id]
    end

    test "keeps each trace's waypoints together when traces start at the same time" do
      [a, b] =
        for _ <- 1..2 do
          trace = trace_fixture(%{starts_at_utc: ~U[2026-05-08 14:00:00Z]})
          waypoint_fixture(trace, %{position: 0})
          waypoint_fixture(trace, %{position: 1})
          trace
        end

      trace_ids = Enum.map(Traces.list_waypoints(), & &1.trace_id)

      assert trace_ids in [[a.id, a.id, b.id, b.id], [b.id, b.id, a.id, a.id]]
    end
  end

  describe "list_entries_for_trace/2" do
    test "published, live, local entries newest first, without drafts or deleted ones" do
      trace = trace_fixture()
      older = post_fixture(%{published_at_utc: ~U[2026-01-01 00:00:00Z]})
      newer = post_fixture(%{published_at_utc: ~U[2026-02-01 00:00:00Z]})
      draft = draft_post_fixture()
      deleted = post_fixture(%{tombstoned_at: ~U[2026-03-01 00:00:00Z]})
      remote = post_fixture(%{origin: :remote})
      unlinked = post_fixture()

      for entry <- [older, newer, draft, deleted, remote], do: entry_trace_fixture(entry, trace)
      entry_trace_fixture(unlinked, trace_fixture())

      assert Enum.map(Traces.list_entries_for_trace(trace, nil), & &1.id) == [newer.id, older.id]
    end

    test "lists only entries the viewer may see" do
      trace = trace_fixture()
      author = Revix.PeopleFixtures.person_fixture()
      public = post_fixture(%{author_uri: author.uri, visibility: :public})
      private = post_fixture(%{author_uri: author.uri, visibility: :private})
      for entry <- [public, private], do: entry_trace_fixture(entry, trace)

      assert Enum.map(Traces.list_entries_for_trace(trace, nil), & &1.id) == [public.id]

      assert private.id in Enum.map(
               Traces.list_entries_for_trace(trace, Revix.People.Scope.for_person(author)),
               & &1.id
             )
    end
  end

  describe "can_edit?/2" do
    test "only a contributor or owner who wrote the trace" do
      author = scope_fixture(:contributor)
      trace = trace_fixture(%{author_uri: author.person.uri})

      assert Traces.can_edit?(author, trace)
      assert Traces.can_edit?(%{author | role: :owner}, trace)
      refute Traces.can_edit?(%{author | role: :user}, trace)
      refute Traces.can_edit?(scope_fixture(:owner), trace)
      refute Traces.can_edit?(scope_fixture(:contributor), trace)
      refute Traces.can_edit?(nil, trace)
    end
  end

  describe "update_trace/3" do
    setup do
      author = scope_fixture(:contributor)
      %{author: author, trace: trace_fixture(%{author_uri: author.person.uri})}
    end

    test "renames the trace, ignoring other fields", %{author: author, trace: trace} do
      assert {:ok, %Trace{name: "Renamed", author_uri: uri}} =
               Traces.update_trace(author, trace, %{
                 "name" => "Renamed",
                 "author_uri" => "https://evil.example/x"
               })

      assert uri == author.person.uri
    end

    test "moves the trace to another time zone, keeping its UTC times", %{
      author: author,
      trace: trace
    } do
      assert {:ok, updated} =
               Traces.update_trace(author, trace, %{"starts_tz" => "America/Phoenix"})

      assert %Trace{starts_tz: "America/Phoenix", ends_tz: "America/Phoenix"} = updated
      assert updated.starts_at_utc == trace.starts_at_utc
      assert updated.ends_at_utc == trace.ends_at_utc
      assert updated.starts_at_local == ~N[2026-05-08 07:00:00]
      assert updated.ends_at_local == ~N[2026-05-08 08:00:00]
      assert Repo.get!(Trace, trace.id).starts_at_local == ~N[2026-05-08 07:00:00]
    end

    test "keeps the time zone when only renaming", %{author: author, trace: trace} do
      assert {:ok, updated} = Traces.update_trace(author, trace, %{"name" => "Renamed"})

      assert {updated.starts_tz, updated.starts_at_local, updated.ends_at_local} ==
               {trace.starts_tz, trace.starts_at_local, trace.ends_at_local}
    end

    test "refuses an unknown time zone", %{author: author, trace: trace} do
      assert {:error, changeset} =
               Traces.update_trace(author, trace, %{"starts_tz" => "Mars/Olympus"})

      assert %{starts_tz: ["is not a valid timezone"]} = errors_on(changeset)
      assert Repo.get!(Trace, trace.id).starts_tz == "America/Denver"
    end

    test "requires a time zone", %{author: author, trace: trace} do
      assert {:error, changeset} = Traces.update_trace(author, trace, %{"starts_tz" => ""})
      assert %{starts_tz: ["can't be blank"]} = errors_on(changeset)
    end

    test "requires a name", %{author: author, trace: trace} do
      assert {:error, changeset} = Traces.update_trace(author, trace, %{"name" => ""})
      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end

    test "refuses anyone else", %{author: author, trace: trace} do
      for scope <- [scope_fixture(:owner), %{author | role: :user}, nil] do
        assert {:error, :unauthorized} = Traces.update_trace(scope, trace, %{"name" => "Nope"})
      end

      assert Repo.get!(Trace, trace.id).name == trace.name
    end
  end

  describe "delete_trace/2" do
    test "removes the trace, its waypoints, entry links, and files" do
      author = scope_fixture(:contributor)
      trace = create!(author)
      post = post_fixture(%{author_uri: author.person.uri})
      entry_trace_fixture(post, trace)

      assert {:ok, %Trace{}} = Traces.delete_trace(author, trace)

      assert Repo.get(Trace, trace.id) == nil
      assert Repo.aggregate(from(w in Waypoint, where: w.trace_id == ^trace.id), :count) == 0
      assert Repo.aggregate(EntryTrace, :count) == 0
      refute File.exists?(stored_path(trace, "trace.gpx"))
      refute File.exists?(stored_path(trace, "raw.gpx"))
      assert Repo.get(Revix.Entries.Entry, post.id)
    end

    test "refuses anyone but the author" do
      author = scope_fixture(:contributor)
      trace = trace_fixture(%{author_uri: author.person.uri})

      for scope <- [
            scope_fixture(:owner),
            scope_fixture(:contributor),
            %{author | role: :user},
            nil
          ] do
        assert {:error, :unauthorized} = Traces.delete_trace(scope, trace)
      end

      assert Repo.get(Trace, trace.id)
    end
  end

  describe "delete_waypoint/2" do
    test "removes the waypoint and rewrites the normalized GPX without it" do
      author = scope_fixture(:contributor)
      trace = create!(author)
      stored = File.read!(stored_path(trace, "trace.gpx"))
      {:ok, before} = GpxTrace.parse(stored)
      marked = Enum.find(trace.waypoints, &(&1.kind == :marked))

      assert {:ok, %Waypoint{}} = Traces.delete_waypoint(author, marked)

      {:ok, %Trace{waypoints: kept}} = Traces.get_trace(trace.id)
      refute Enum.any?(kept, &(&1.id == marked.id))
      assert length(kept) == length(trace.waypoints) - 1

      {:ok, rewritten} = GpxTrace.parse_file(stored_path(trace, "trace.gpx"))
      assert rewritten.tracks == before.tracks
      assert rewritten.name == before.name
      assert Enum.map(rewritten.waypoints, & &1.name) == Enum.map(kept, & &1.name)

      assert Enum.map(rewritten.waypoints, &{&1.lon, &1.lat}) ==
               Enum.map(kept, & &1.coordinates.coordinates)

      assert Enum.map(rewritten.waypoints, & &1.time) == Enum.map(kept, & &1.time_utc)
      assert stored_ids(trace) == Enum.map(kept, & &1.id)
      assert File.read!(stored_path(trace, "trace.gpx")) =~ "<type>start</type>"
    end

    test "refuses anyone but the author" do
      author = scope_fixture(:contributor)
      trace = create!(author)
      stored = File.read!(stored_path(trace, "trace.gpx"))
      [waypoint | _] = trace.waypoints

      for scope <- [
            scope_fixture(:owner),
            scope_fixture(:contributor),
            %{author | role: :user},
            nil
          ] do
        assert {:error, :unauthorized} = Traces.delete_waypoint(scope, waypoint)
      end

      assert Repo.get(Waypoint, waypoint.id)
      assert File.read!(stored_path(trace, "trace.gpx")) == stored
    end

    test "keeps the waypoint when the stored GPX can't be read" do
      author = scope_fixture(:contributor)
      trace = trace_fixture(%{author_uri: author.person.uri})
      waypoint = waypoint_fixture(trace)

      assert {:error, :enoent} = Traces.delete_waypoint(author, waypoint)
      assert Repo.get(Waypoint, waypoint.id)
    end
  end

  describe "changing a waypoint that is gone or can't be stored" do
    setup do
      author = scope_fixture(:contributor)
      trace = create!(author)
      %{author: author, trace: trace, waypoint: hd(trace.waypoints)}
    end

    test "a waypoint deleted elsewhere is not found", %{author: author, waypoint: waypoint} do
      assert {:ok, _} = Traces.delete_waypoint(author, waypoint)

      assert {:error, :not_found} = Traces.delete_waypoint(author, waypoint)
      assert {:error, :not_found} = Traces.rename_waypoint(author, waypoint, "Lunch")
    end

    test "a waypoint of a deleted trace is not found", %{
      author: author,
      trace: trace,
      waypoint: waypoint
    } do
      {:ok, _} = Traces.delete_trace(author, trace)

      assert {:error, :not_found} = Traces.delete_waypoint(author, waypoint)
      assert {:error, :not_found} = Traces.rename_waypoint(author, waypoint, "Lunch")
    end

    test "the change is undone when the GPX can't be stored", %{
      author: author,
      trace: trace,
      waypoint: waypoint
    } do
      path = stored_path(trace, "trace.gpx")
      stored = File.read!(path)
      File.chmod!(path, 0o444)
      on_exit(fn -> File.chmod(path, 0o644) end)

      assert {:error, :storage_failed} = Traces.delete_waypoint(author, waypoint)
      assert {:error, :storage_failed} = Traces.rename_waypoint(author, waypoint, "Lunch")

      assert %Waypoint{name: name} = Repo.get(Waypoint, waypoint.id)
      assert name == waypoint.name
      assert Repo.get!(Trace, trace.id).file == trace.file
      assert File.read!(path) == stored
    end

    test "moves the GPX to a new version, so cached copies aren't used", %{
      author: author,
      trace: trace,
      waypoint: waypoint
    } do
      old = %{trace.file | updated_at: ~N[2026-01-01 00:00:00]}
      trace |> Ecto.Changeset.change(file: old) |> Repo.update!()

      {:ok, _} = Traces.rename_waypoint(author, waypoint, "Lunch")
      renamed = Repo.get!(Trace, trace.id).file.updated_at
      assert NaiveDateTime.after?(renamed, old.updated_at)

      trace |> Ecto.Changeset.change(file: old) |> Repo.update!()
      {:ok, _} = Traces.delete_waypoint(author, waypoint)
      assert NaiveDateTime.after?(Repo.get!(Trace, trace.id).file.updated_at, old.updated_at)
    end

    test "rewrites from the waypoints as they are now, not as the caller loaded them", %{
      author: author,
      trace: trace
    } do
      [first, second | _] = trace.waypoints
      {:ok, _} = Traces.rename_waypoint(author, first, "Renamed First")

      {:ok, _} = Traces.delete_waypoint(author, second)

      {:ok, gpx} = GpxTrace.parse_file(stored_path(trace, "trace.gpx"))
      assert "Renamed First" in Enum.map(gpx.waypoints, & &1.name)
    end
  end

  describe "rename_waypoint/3" do
    setup do
      author = scope_fixture(:contributor)
      trace = create!(author)
      %{author: author, trace: trace, stop: Enum.find(trace.waypoints, &(&1.kind == :stop))}
    end

    defp stored_names(trace) do
      {:ok, gpx} = GpxTrace.parse_file(stored_path(trace, "trace.gpx"))
      Enum.map(gpx.waypoints, & &1.name)
    end

    test "renames the waypoint and rewrites the normalized GPX", %{
      author: author,
      trace: trace,
      stop: stop
    } do
      {:ok, before} = GpxTrace.parse_file(stored_path(trace, "trace.gpx"))

      assert {:ok, %Waypoint{name: "Lunch"}} = Traces.rename_waypoint(author, stop, "  Lunch ")

      assert Repo.get!(Waypoint, stop.id).name == "Lunch"
      {:ok, %Trace{waypoints: waypoints}} = Traces.get_trace(trace.id)
      assert stored_names(trace) == Enum.map(waypoints, & &1.name)
      assert "Lunch" in stored_names(trace)
      assert length(waypoints) == length(trace.waypoints)

      {:ok, after_rename} = GpxTrace.parse_file(stored_path(trace, "trace.gpx"))
      assert after_rename.tracks == before.tracks
    end

    test "a blank name clears it, so the kind labels the waypoint", %{
      author: author,
      trace: trace,
      stop: stop
    } do
      assert {:ok, %Waypoint{name: nil}} = Traces.rename_waypoint(author, stop, "  ")

      assert Repo.get!(Waypoint, stop.id).name == nil
      assert length(Enum.reject(stored_names(trace), &is_nil/1)) == length(trace.waypoints) - 1
    end

    test "refuses a name over 200 characters, changing nothing", %{
      author: author,
      trace: trace,
      stop: stop
    } do
      stored = File.read!(stored_path(trace, "trace.gpx"))

      assert {:error, %Ecto.Changeset{errors: [name: _]}} =
               Traces.rename_waypoint(author, stop, String.duplicate("a", 201))

      assert Repo.get!(Waypoint, stop.id).name == stop.name
      assert File.read!(stored_path(trace, "trace.gpx")) == stored
      assert {:ok, %Waypoint{}} = Traces.rename_waypoint(author, stop, String.duplicate("a", 200))
    end

    test "refuses anyone but the author", %{author: author, trace: trace, stop: stop} do
      stored = File.read!(stored_path(trace, "trace.gpx"))

      for scope <- [
            scope_fixture(:owner),
            scope_fixture(:contributor),
            %{author | role: :user},
            nil
          ] do
        assert {:error, :unauthorized} = Traces.rename_waypoint(scope, stop, "Lunch")
      end

      assert Repo.get!(Waypoint, stop.id).name == stop.name
      assert File.read!(stored_path(trace, "trace.gpx")) == stored
    end
  end

  describe "waypoint places" do
    setup do
      author = scope_fixture(:contributor)
      trace = trace_fixture(%{author_uri: author.person.uri})
      %{author: author, waypoint: waypoint_fixture(trace), place: place_fixture()}
    end

    test "link_waypoint_place/3 and unlink_waypoint_place/2", %{
      author: author,
      waypoint: waypoint,
      place: place
    } do
      assert {:ok, %Waypoint{place_uri: uri}} =
               Traces.link_waypoint_place(author, waypoint, place)

      assert uri == place.uri
      assert Repo.get!(Waypoint, waypoint.id).place_uri == place.uri

      assert {:ok, %Waypoint{place_uri: nil}} =
               Traces.unlink_waypoint_place(author, Repo.get!(Waypoint, waypoint.id))

      assert Repo.get!(Waypoint, waypoint.id).place_uri == nil
    end

    test "refuse anyone but the author", %{author: author, waypoint: waypoint, place: place} do
      Traces.link_waypoint_place(author, waypoint, place)

      for scope <- [
            scope_fixture(:owner),
            scope_fixture(:contributor),
            %{author | role: :user},
            nil
          ] do
        assert {:error, :unauthorized} =
                 Traces.link_waypoint_place(scope, waypoint, place_fixture())

        assert {:error, :unauthorized} = Traces.unlink_waypoint_place(scope, waypoint)
      end

      assert Repo.get!(Waypoint, waypoint.id).place_uri == place.uri
    end
  end

  describe "entry traces" do
    setup do
      author = scope_fixture(:contributor)

      %{
        post: post_fixture(%{author_uri: author.person.uri}),
        trace: trace_fixture(%{author_uri: author.person.uri})
      }
    end

    test "attach_trace_to_entry/3 links a trace once", %{post: post, trace: trace} do
      assert {:ok, %EntryTrace{position: 2}} = Traces.attach_trace_to_entry(post, trace, 2)
      assert {:ok, %EntryTrace{}} = Traces.attach_trace_to_entry(post, trace, 3)

      assert [%EntryTrace{position: 2}] = Repo.all(EntryTrace)
    end

    test "attach_trace_to_entry/3 refuses a trace by someone else", %{post: post} do
      assert {:error, :unauthorized} = Traces.attach_trace_to_entry(post, trace_fixture(), 0)
      assert Repo.aggregate(EntryTrace, :count) == 0
    end

    test "detach_trace_from_entry/2 removes only the link", %{post: post, trace: trace} do
      entry_trace_fixture(post, trace)
      other = post_fixture(%{author_uri: post.author_uri})
      entry_trace_fixture(other, trace)

      assert :ok = Traces.detach_trace_from_entry(post, trace)

      assert [%EntryTrace{entry_id: entry_id}] = Repo.all(EntryTrace)
      assert entry_id == other.id
      assert Repo.get(Trace, trace.id)
    end

    test "detach_trace_from_entry/2 keeps the entry's other traces", %{post: post, trace: trace} do
      kept = trace_fixture(%{author_uri: post.author_uri})
      entry_trace_fixture(post, trace)
      entry_trace_fixture(post, kept)

      assert :ok = Traces.detach_trace_from_entry(post, trace)

      assert [%EntryTrace{trace_id: trace_id}] = Repo.all(EntryTrace)
      assert trace_id == kept.id
    end
  end

  describe "reprocess_trace/2" do
    # Stands in for a trace uploaded before gaps were detected: its gap
    # waypoint is deleted, and two of its stops carry the author's edits.
    setup do
      author = scope_fixture(:contributor)

      trace =
        create!(author, %{"timezone" => "America/Denver"}, gpx_upload("gap.gpx", gap_gpx_path()))

      gap = Enum.find(trace.waypoints, &(&1.kind == :gap))
      {:ok, _} = Traces.delete_waypoint(author, gap)

      [renamed, linked | _] = Enum.filter(trace.waypoints, &(&1.kind == :stop))
      {:ok, _} = Traces.rename_waypoint(author, renamed, "Lunch")
      place = place_fixture()
      {:ok, _} = Traces.link_waypoint_place(author, linked, place)

      {:ok, trace} = Traces.get_trace(trace.id)

      %{
        author: author,
        trace: trace,
        gap: gap,
        renamed: renamed,
        linked: linked,
        place: place
      }
    end

    defp kinds(trace), do: trace.waypoints |> Enum.map(& &1.kind) |> Enum.frequencies()

    defp rows(trace) do
      {:ok, trace} = Traces.get_trace(trace.id)

      Enum.map(
        trace.waypoints,
        &{&1.id, &1.kind, &1.name, &1.place_uri, &1.time_utc, &1.end_time_utc, &1.position}
      )
    end

    test "a new upload records the gap with its bounds", %{gap: gap} do
      assert gap.name == "Recording gap"
      assert gap.time_utc == ~U[2026-05-08 14:23:20Z]
      assert gap.end_time_utc == ~U[2026-05-08 15:20:56Z]
    end

    test "adds the recording gap and keeps the stops and their edits", %{
      author: author,
      trace: trace,
      renamed: renamed,
      linked: linked,
      place: place
    } do
      assert kinds(trace) == %{start: 1, stop: 4, end: 1}
      before = Map.new(trace.waypoints, &{&1.id, &1})

      assert {:ok, %Trace{id: id} = reprocessed} = Traces.reprocess_trace(author, trace)
      assert id == trace.id
      assert kinds(reprocessed) == %{start: 1, stop: 4, end: 1, gap: 1}

      for waypoint <- reprocessed.waypoints, waypoint.kind != :gap do
        assert Map.has_key?(before, waypoint.id)
      end

      assert Repo.get!(Waypoint, renamed.id).name == "Lunch"
      assert Repo.get!(Waypoint, linked.id).place_uri == place.uri

      gap = Enum.find(reprocessed.waypoints, &(&1.kind == :gap))

      assert {gap.time_utc, gap.end_time_utc} ==
               {~U[2026-05-08 14:23:20Z], ~U[2026-05-08 15:20:56Z]}

      assert Enum.map(reprocessed.waypoints, & &1.position) == Enum.to_list(0..6)

      assert stored_ids(trace) == Enum.map(reprocessed.waypoints, & &1.id)

      assert File.read!(stored_path(trace, "trace.gpx")) =~
               "<revix:end>2026-05-08T15:20:56Z</revix:end>"
    end

    test "running it again changes nothing", %{author: author, trace: trace} do
      {:ok, _} = Traces.reprocess_trace(author, trace)
      once = rows(trace)

      {:ok, again} = Traces.reprocess_trace(author, trace)

      assert rows(trace) == once
      assert length(again.waypoints) == 7
    end

    test "keeps unmatched waypoints the author edited and drops the rest", %{
      author: author,
      trace: trace,
      place: place
    } do
      untouched = waypoint_fixture(trace, %{time_utc: ~U[2026-05-08 20:00:00Z], position: 10})
      # At the gap's time, but a stop: it must not stand in for the gap.
      other_kind = waypoint_fixture(trace, %{time_utc: ~U[2026-05-08 14:23:20Z], position: 15})
      gap = waypoint_fixture(trace, %{kind: :gap, name: "Recording gap", position: 11})

      unnamed =
        waypoint_fixture(trace, %{name: nil, time_utc: ~U[2026-05-08 20:01:00Z], position: 12})

      named =
        waypoint_fixture(trace, %{
          name: "Summit",
          time_utc: ~U[2026-05-08 20:02:00Z],
          position: 13
        })

      placed =
        waypoint_fixture(trace, %{
          place_uri: place.uri,
          time_utc: ~U[2026-05-08 20:03:00Z],
          position: 14
        })

      # Another kind's default name is still a rename.
      other_name =
        waypoint_fixture(trace, %{
          name: "Recording gap",
          time_utc: ~U[2026-05-08 20:04:00Z],
          position: 16
        })

      {:ok, trace} = Traces.get_trace(trace.id)

      {:ok, reprocessed} = Traces.reprocess_trace(author, trace)

      ids = Enum.map(reprocessed.waypoints, & &1.id)
      refute untouched.id in ids
      refute other_kind.id in ids
      refute gap.id in ids
      # A cleared name is an edit too.
      assert Enum.take(ids, -4) == [unnamed.id, named.id, placed.id, other_name.id]
      assert Enum.map(reprocessed.waypoints, & &1.position) == Enum.to_list(0..10)
      assert stored_ids(trace) == ids
    end

    test "matches an untimed waypoint by where it is" do
      author = scope_fixture(:contributor)

      contents =
        gap_gpx_path()
        |> File.read!()
        |> String.replace(
          "</metadata>",
          ~s(</metadata>\n  <wpt lat="40.0010000" lon="-105.0000000"><name>Bench</name></wpt>)
        )

      trace = create!(author, %{}, write_upload(contents))
      bench = Enum.find(trace.waypoints, &(&1.name == "Bench"))
      {:ok, _} = Traces.rename_waypoint(author, bench, "Old bench")

      {:ok, reprocessed} = Traces.reprocess_trace(author, trace)

      assert [%Waypoint{id: id, kind: :marked, time_utc: nil}] =
               Enum.filter(reprocessed.waypoints, &(&1.name == "Old bench"))

      assert id == bench.id
      refute Enum.any?(reprocessed.waypoints, &(&1.name == "Bench"))
    end

    test "drops an unmatched file waypoint unless the author renamed it" do
      author = scope_fixture(:contributor)

      contents =
        gap_gpx_path()
        |> File.read!()
        |> String.replace(
          "</metadata>",
          ~s(</metadata>\n  <wpt lat="40.0010000" lon="-105.0000000"><name>Bench</name></wpt>)
        )

      trace = create!(author, %{}, write_upload(contents))

      stale =
        waypoint_fixture(trace, %{
          kind: :marked,
          name: "Bench",
          lat_lon: {41.0, -105.0},
          time_utc: nil,
          position: 20
        })

      renamed =
        waypoint_fixture(trace, %{
          kind: :marked,
          name: "Picnic",
          lat_lon: {41.0, -105.0},
          time_utc: nil,
          position: 21
        })

      {:ok, reprocessed} = Traces.reprocess_trace(author, trace)

      ids = Enum.map(reprocessed.waypoints, & &1.id)
      refute stale.id in ids
      assert List.last(ids) == renamed.id
    end

    test "refreshes the summary in the trace's own time zone", %{author: author, trace: trace} do
      {:ok, trace} = Traces.update_trace(author, trace, %{starts_tz: "Europe/Paris"})

      trace
      |> Ecto.Changeset.change(
        distance_meters: 0.0,
        starts_at_utc: ~U[2000-01-01 00:00:00Z],
        ends_at_utc: ~U[2000-01-01 00:00:00Z]
      )
      |> Repo.update!()

      {:ok, reprocessed} = Traces.reprocess_trace(author, Repo.get!(Trace, trace.id))

      {:ok, gpx} = GpxTrace.parse_file(gap_gpx_path())
      summary = gpx |> GpxTrace.normalize() |> GpxTrace.summarize()

      assert reprocessed.distance_meters == summary.distance_meters
      assert reprocessed.starts_at_utc == ~U[2026-05-08 14:00:00Z]
      assert reprocessed.ends_at_utc == DateTime.truncate(summary.ends_at, :second)
      assert reprocessed.starts_at_local == ~N[2026-05-08 16:00:00]

      assert reprocessed.ends_at_local ==
               summary.ends_at
               |> DateTime.truncate(:second)
               |> DateTime.shift_zone!("Europe/Paris")
               |> DateTime.to_naive()

      assert {reprocessed.starts_tz, reprocessed.ends_tz} == {"Europe/Paris", "Europe/Paris"}
      assert reprocessed.name == trace.name
    end

    test "refuses anyone but the author", %{author: author, trace: trace} do
      before = rows(trace)

      for scope <- [
            scope_fixture(:owner),
            scope_fixture(:contributor),
            %{author | role: :user},
            nil
          ] do
        assert {:error, :unauthorized} = Traces.reprocess_trace(scope, trace)
      end

      assert rows(trace) == before
    end

    test "a deleted trace is not found", %{author: author, trace: trace} do
      {:ok, _} = Traces.delete_trace(author, trace)

      assert {:error, :not_found} = Traces.reprocess_trace(author, trace)
    end

    test "leaves the trace as it was when the original can't be read or parsed", %{
      author: author,
      trace: trace
    } do
      before = rows(trace)
      stored = File.read!(stored_path(trace, "trace.gpx"))
      raw = stored_path(trace, "raw.gpx")

      File.write!(raw, "not a gpx file")
      assert {:error, _} = Traces.reprocess_trace(author, trace)

      File.rm!(raw)
      assert {:error, :enoent} = Traces.reprocess_trace(author, trace)

      assert rows(trace) == before
      assert Repo.get!(Trace, trace.id).file == trace.file
      assert File.read!(stored_path(trace, "trace.gpx")) == stored
    end

    test "leaves the trace as it was when the GPX can't be stored", %{
      author: author,
      trace: trace
    } do
      before = rows(trace)
      path = stored_path(trace, "trace.gpx")
      stored = File.read!(path)
      File.chmod!(path, 0o444)
      on_exit(fn -> File.chmod(path, 0o644) end)

      assert {:error, :storage_failed} = Traces.reprocess_trace(author, trace)

      assert rows(trace) == before
      assert Repo.get!(Trace, trace.id).distance_meters == trace.distance_meters
      assert File.read!(path) == stored
    end
  end
end
