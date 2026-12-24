defmodule Revix.Traces.Processor do
  @moduledoc """
  Normalizes a parsed GPX trace: thins redundant trackpoints, detects stops,
  and turns each stop into a waypoint.

  The algorithm is carried over from Klaxon unchanged in its results; its
  thresholds came from trial and error on real recordings. A golden test pins
  this module's output to the output of Klaxon's original processor.

  0. `recording_gaps/2` finds stretches longer than `:gap` seconds between
     consecutive fixes (in time order, across segments), before any thinning, and
     marks each with a `:gap` waypoint. Revix's own addition: a gap says
     only that no fixes were recorded, not why or where the person was.
  1. `preprocess_trace/2` thins each segment (`filter_trackpoints/3`): a
     trackpoint is kept when it is at least `:distance_gap` meters or
     `:time_gap` seconds from the last *kept* point.
  2. `process_trace/2` splits each segment into go and stop groups. A stop is
     a run of points within `:radius` meters of the point that opened it,
     lasting at least `:duration` seconds, not counting time inside a
     recording gap. Each stop becomes a waypoint at its
     spherical center, and travel to and from that center is filled in at
     `:speed` m/s. The stop's own points are dropped, so a stop splits its
     segment in two.
  3. `drop_stray_waypoints/2` drops waypoints from the file that lie far from
     the track or well outside its time span. Revix's own addition.
  4. `add_endpoints/2` adds Start and End waypoints where the trace does not
     already begin or end at a stop or at a waypoint from the file. This step
     is Revix's own addition.

  Klaxon quirks preserved on purpose, because they shape the output:
  a stop group opens as `[previous, current]` and is reversed when emitted, so
  its first two points come out swapped (the dwell is then measured from the
  second point); a trace that starts stopped yields an empty go group, and so
  an empty segment; track names are dropped by `process_trace/2`; and points
  are sorted by whole unix seconds with a strict `<`.
  """
  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint, Waypoint}

  # meters
  @default_radius 50.0
  # seconds (5 minutes)
  @default_duration 300.0
  # seconds between consecutive fixes, past which recording counts as stopped
  @default_gap 300
  # meters/second
  @default_speed 1.4
  # seconds
  @default_time_gap 5
  # meters
  @default_distance_gap 5
  # meters from the nearest trackpoint, past which a file waypoint is dropped
  @default_max_distance 1000.0
  # seconds outside the trace's time span, past which a file waypoint is dropped
  @default_time_margin 900

  @doc """
  Runs the whole pipeline: find recording gaps, preprocess, process (leaving
  gap time out of stops), add the gaps, drop strays, then add endpoints.
  """
  def normalize(%Gpx{} = trace, opts \\ []) do
    gaps = recording_gaps(trace, opts)

    opts =
      Keyword.merge(opts,
        gaps: Enum.map(gaps, &{&1.time, &1.end_time}),
        span: trace |> all_trackpoints() |> time_span()
      )

    trace
    |> preprocess_trace(opts)
    |> process_trace(opts)
    |> then(&%{&1 | waypoints: &1.waypoints ++ gaps})
    |> drop_stray_waypoints(opts)
    |> add_endpoints(opts)
  end

  @doc "The name this module gives a waypoint of `kind` that it makes."
  def default_name(:start), do: "Start"
  def default_name(:end), do: "End"
  def default_name(:stop), do: "Stop"
  def default_name(:gap), do: "Recording gap"

  ## Recording gaps

  @doc """
  One `:gap` waypoint for each pair of consecutive fixes, in time order,
  more than `:gap` seconds apart, however far apart they are. Fixes are
  consecutive across segments and tracks too, so a pause the recording app
  marked with a new segment is a gap as well. It sits at the first fix,
  timed there, with `end_time` the second fix's time.
  """
  def recording_gaps(%Gpx{} = trace, opts \\ []) do
    gap_ms = Keyword.get(opts, :gap, @default_gap) * 1000

    # Sorting needs the fixes as one list; the pairs are streamed, so only
    # the few gaps found are ever collected.
    trace
    |> all_trackpoints()
    |> Enum.sort_by(& &1.time, DateTime)
    |> Stream.chunk_every(2, 1, :discard)
    |> Stream.filter(fn [from, to] ->
      DateTime.diff(to.time, from.time, :millisecond) > gap_ms
    end)
    |> Enum.map(&gap_waypoint/1)
  end

  defp gap_waypoint([from, to]) do
    %Waypoint{
      name: default_name(:gap),
      kind: :gap,
      lat: from.lat,
      lon: from.lon,
      ele: from.ele,
      time: from.time,
      end_time: to.time
    }
  end

  ## Preprocessing

  def preprocess_trace(%Gpx{} = trace, opts \\ []) do
    time_gap = Keyword.get(opts, :time_gap, @default_time_gap)
    distance_gap = Keyword.get(opts, :distance_gap, @default_distance_gap)

    %{trace | tracks: Enum.map(trace.tracks, &preprocess_track(&1, time_gap, distance_gap))}
  end

  defp preprocess_track(%Track{} = track, time_gap, distance_gap) do
    %{track | segments: Enum.map(track.segments, &preprocess_segment(&1, time_gap, distance_gap))}
  end

  defp preprocess_segment(%Segment{} = segment, time_gap, distance_gap) do
    trackpoints =
      segment.trackpoints |> filter_trackpoints(time_gap, distance_gap) |> Enum.to_list()

    %Segment{trackpoints: trackpoints}
  end

  @doc """
  Thins trackpoints, comparing each point with the last point kept. The first
  point is always kept, and so is the last unless it was already kept.
  """
  def filter_trackpoints([], _time_gap, _distance_gap), do: []
  def filter_trackpoints([_] = trackpoints, _time_gap, _distance_gap), do: trackpoints

  def filter_trackpoints(trackpoints, time_gap, distance_gap) do
    trackpoints
    |> Stream.chunk_every(2, 1)
    |> Stream.transform(nil, &filter_step(&1, &2, time_gap, distance_gap))
  end

  defp filter_step([point1, point2], nil, time_gap, distance_gap) do
    emit_first_pair(keep_trackpoint?(point1, point2, time_gap, distance_gap), point1, point2)
  end

  defp filter_step([_point1, point2], last_kept, time_gap, distance_gap) do
    emit_next(keep_trackpoint?(last_kept, point2, time_gap, distance_gap), point2, last_kept)
  end

  defp filter_step([last], last_kept, _time_gap, _distance_gap) do
    emit_last(same_trackpoint?(last, last_kept), last, last_kept)
  end

  defp emit_first_pair(true, point1, point2), do: {[point1, point2], point2}
  defp emit_first_pair(false, point1, _point2), do: {[point1], point1}

  defp emit_next(true, point, _last_kept), do: {[point], point}
  defp emit_next(false, _point, last_kept), do: {[], last_kept}

  defp emit_last(true, _last, last_kept), do: {[], last_kept}
  defp emit_last(false, last, _last_kept), do: {[last], last}

  defp keep_trackpoint?(point1, point2, time_gap, distance_gap) do
    distance(point1, point2) >= distance_gap or
      abs(DateTime.diff(point1.time, point2.time, :second)) >= time_gap
  end

  defp same_trackpoint?(point1, point2), do: point1.time == point2.time

  ## Stop detection

  @doc """
  Splits every segment at its stops. Returns the trace with the original
  waypoints followed by one `:stop` waypoint per stop.
  """
  def process_trace(%Gpx{} = trace, opts \\ []) do
    processed = Enum.map(trace.tracks, &process_track(&1, opts))

    %{
      trace
      | tracks: Enum.map(processed, &elem(&1, 0)),
        waypoints: trace.waypoints ++ Enum.flat_map(processed, &elem(&1, 1))
    }
  end

  defp process_track(%Track{} = track, opts) do
    processed = Enum.map(track.segments, &process_trackpoints(&1.trackpoints, opts))

    segments =
      Enum.flat_map(processed, fn {lists, _} -> Enum.map(lists, &%Segment{trackpoints: &1}) end)

    {%Track{segments: segments}, Enum.flat_map(processed, &elem(&1, 1))}
  end

  @doc """
  Turns one segment's trackpoints into `{trackpoint_lists, stop_waypoints}`:
  one list per go group, with travel to and from neighbouring stops assumed.
  """
  def process_trackpoints(trackpoints, opts \\ []) do
    radius = Keyword.get(opts, :radius, @default_radius)
    duration = Keyword.get(opts, :duration, @default_duration)
    speed = Keyword.get(opts, :speed, @default_speed)
    gaps = Keyword.get(opts, :gaps, [])

    groups =
      trackpoints
      |> chunk_trackpoints_by_radius(radius)
      |> remap_trackpoint_groups_by_duration(duration, gaps)
      |> recombine_trackpoint_groups_by_type()
      |> apply_centerpoint_to_stop_groups()
      |> Enum.to_list()

    waypoints = waypoints_from_stop_groups(groups)

    trackpoint_lists =
      groups
      |> apply_assumed_trackpoints(1, speed)
      |> Enum.reverse()
      |> apply_assumed_trackpoints(-1, speed)
      |> Enum.reverse()
      |> filter_go_groups()
      |> Enum.map(&sorted_trackpoints/1)

    {trackpoint_lists, waypoints}
  end

  defp waypoints_from_stop_groups(groups) do
    groups
    |> filter_stop_groups()
    |> Enum.map(fn {:stop, trackpoints, {lon, lat}} ->
      %Waypoint{
        name: "Stop",
        kind: :stop,
        lon: lon,
        lat: lat,
        ele: elevation_of_trackpoints(trackpoints),
        time: datetime_of_trackpoints(trackpoints)
      }
    end)
  end

  @doc """
  Chunks trackpoints into `{:go, points}` and `{:stop, points}` groups in one
  forward pass. While going, a point within `radius` of the previous point
  opens a stop with both; while stopped, the stop lasts while points stay
  within `radius` of the point that opened it.
  """
  def chunk_trackpoints_by_radius(trackpoints, radius \\ @default_radius)
  def chunk_trackpoints_by_radius([], _radius), do: []

  def chunk_trackpoints_by_radius(trackpoints, radius) when is_number(radius) do
    Stream.chunk_while(trackpoints, [], &chunk_step(&1, &2, radius), &chunk_after/1)
  end

  defp chunk_step(point, [], _radius), do: {:cont, {:go, [point], point}}

  defp chunk_step(point, {:go, [last | rest] = trackpoints, last}, radius) do
    chunk_go(distance(point, last) < radius, point, trackpoints, rest, last)
  end

  defp chunk_step(point, {:stop, trackpoints, anchor}, radius) do
    chunk_stop(distance(point, anchor) < radius, point, trackpoints, anchor)
  end

  # The previous point leaves the go group and opens the stop with this one.
  defp chunk_go(true, point, _trackpoints, rest, last),
    do: {:cont, {:go, Enum.reverse(rest)}, {:stop, [last, point], point}}

  defp chunk_go(false, point, trackpoints, _rest, _last),
    do: {:cont, {:go, [point | trackpoints], point}}

  defp chunk_stop(true, point, trackpoints, anchor),
    do: {:cont, {:stop, [point | trackpoints], anchor}}

  defp chunk_stop(false, point, trackpoints, _anchor),
    do: {:cont, {:stop, Enum.reverse(trackpoints)}, {:go, [point], point}}

  defp chunk_after({type, trackpoints, _}), do: {:cont, {type, Enum.reverse(trackpoints)}, nil}

  @doc """
  Turns stops with a single point, or lasting less than `duration` seconds
  from their first point to their last, back into go groups. Time inside
  any of the `gaps` (`{from, to}` pairs) does not count toward the dwell.
  """
  def remap_trackpoint_groups_by_duration(groups, duration \\ @default_duration, gaps \\ [])
  def remap_trackpoint_groups_by_duration([], _duration, _gaps), do: []

  def remap_trackpoint_groups_by_duration(groups, duration, gaps) do
    Stream.map(groups, &remap_step(&1, duration, gaps))
  end

  defp remap_step({:stop, [_] = trackpoints}, _duration, _gaps), do: {:go, trackpoints}

  defp remap_step({:stop, [first | _] = trackpoints} = group, duration, gaps) do
    span = Enum.min_max_by([first.time, List.last(trackpoints).time], & &1, DateTime)
    dwell = span_seconds(span) - Enum.sum_by(gaps, &overlap_seconds(&1, span))
    remap_dwell(dwell < duration, group, trackpoints)
  end

  defp remap_step(group, _duration, _gaps), do: group

  defp span_seconds({from, to}), do: DateTime.diff(to, from, :second)

  defp overlap_seconds({gap_from, gap_to}, {from, to}) do
    {Enum.max([gap_from, from], DateTime), Enum.min([gap_to, to], DateTime)}
    |> span_seconds()
    |> max(0)
  end

  defp remap_dwell(true, _group, trackpoints), do: {:go, trackpoints}
  defp remap_dwell(false, group, _trackpoints), do: group

  @doc "Joins neighbouring groups of the same type."
  def recombine_trackpoint_groups_by_type([]), do: []

  # Each run of same-type groups collects its point lists, newest first, and
  # joins them once when the run ends: appending as it went would copy the
  # run so far on every group, which is quadratic on a long trace.
  def recombine_trackpoint_groups_by_type(groups) do
    Stream.chunk_while(groups, nil, &recombine_step/2, &recombine_after/1)
  end

  defp recombine_step({type, trackpoints}, nil), do: {:cont, {type, [trackpoints]}}

  defp recombine_step({type, trackpoints}, {type, lists}),
    do: {:cont, {type, [trackpoints | lists]}}

  defp recombine_step({type, trackpoints}, run), do: {:cont, joined(run), {type, [trackpoints]}}

  defp recombine_after(nil), do: {:cont, nil}
  defp recombine_after(run), do: {:cont, joined(run), nil}

  defp joined({type, lists}), do: {type, lists |> Enum.reverse() |> Enum.concat()}

  @doc "Adds each stop group's spherical center as `{:stop, points, {lon, lat}}`."
  def apply_centerpoint_to_stop_groups(groups) do
    Stream.map(groups, &add_centerpoint/1)
  end

  defp add_centerpoint({:stop, trackpoints}),
    do: {:stop, trackpoints, center_of_trackpoints(trackpoints)}

  defp add_centerpoint(group), do: group

  @doc """
  Fills in travel between go groups and the stops beside them. With a
  positive `factor`, a go group followed by a stop gets the stop's center
  appended; with a negative `factor` (run over the reversed groups), a go
  group after a stop gets the center prepended. Times come from the distance
  at `speed` m/s.
  """
  def apply_assumed_trackpoints(groups, factor, speed \\ @default_speed) do
    groups
    |> Enum.chunk_every(2, 1)
    |> Enum.map(&assume_step(&1, factor, speed))
  end

  defp assume_step([{:go, []} = group, _next], _factor, _speed), do: group

  defp assume_step([{:go, trackpoints}, {:stop, _, {lon, lat}}], factor, speed)
       when factor >= 0 do
    {:go, trackpoints ++ [assumed_trackpoint(List.last(trackpoints), lon, lat, factor, speed)]}
  end

  defp assume_step([{:go, trackpoints}, {:stop, _, {lon, lat}}], factor, speed) do
    {:go, [assumed_trackpoint(List.first(trackpoints), lon, lat, factor, speed) | trackpoints]}
  end

  defp assume_step([group | _], _factor, _speed), do: group

  defp assumed_trackpoint(from, lon, lat, factor, speed) do
    %Trackpoint{
      lon: lon,
      lat: lat,
      time: estimate_time_based_on_speed(from, %{lon: lon, lat: lat}, factor, speed)
    }
  end

  def filter_go_groups(groups), do: Stream.filter(groups, &match?({:go, _}, &1))

  def filter_stop_groups(groups), do: Stream.filter(groups, &stop_group?/1)

  defp stop_group?({:stop, _trackpoints}), do: true
  defp stop_group?({:stop, _trackpoints, _center}), do: true
  defp stop_group?(_group), do: false

  defp sorted_trackpoints({:go, trackpoints}) do
    Enum.sort(trackpoints, &(DateTime.to_unix(&1.time) < DateTime.to_unix(&2.time)))
  end

  ## Geometry and time helpers

  @doc "The spherical center (mean unit vector) of the trackpoints, as `{lon, lat}`."
  def center_of_trackpoints(trackpoints) do
    {sum_x, sum_y, sum_z, count} =
      Enum.reduce(trackpoints, {0.0, 0.0, 0.0, 0}, fn %{lon: lon, lat: lat}, {sx, sy, sz, n} ->
        lon_rad = deg2rad(lon)
        lat_rad = deg2rad(lat)

        {sx + :math.cos(lat_rad) * :math.cos(lon_rad),
         sy + :math.cos(lat_rad) * :math.sin(lon_rad), sz + :math.sin(lat_rad), n + 1}
      end)

    avg_x = sum_x / count
    avg_y = sum_y / count
    avg_z = sum_z / count

    lon_center = rad2deg(:math.atan2(avg_y, avg_x))
    lat_center = rad2deg(:math.atan2(avg_z, :math.sqrt(avg_x * avg_x + avg_y * avg_y)))

    {lon_center, lat_center}
  end

  defp deg2rad(deg), do: deg * :math.pi() / 180.0
  defp rad2deg(rad), do: rad * 180.0 / :math.pi()

  @doc "Halfway, in whole seconds, from the first trackpoint's time to the last's."
  def datetime_of_trackpoints([%{time: first} | _] = trackpoints) do
    seconds = DateTime.diff(List.last(trackpoints).time, first, :second)
    DateTime.add(first, div(seconds, 2), :second)
  end

  @doc "The mean elevation of the trackpoints that have one, or nil."
  def elevation_of_trackpoints(trackpoints) do
    trackpoints
    |> Enum.reduce({0, 0.0}, &sum_elevation/2)
    |> mean_elevation()
  end

  defp sum_elevation(%{ele: nil}, acc), do: acc
  defp sum_elevation(%{ele: ele}, {0, _sum}), do: {1, ele}
  defp sum_elevation(%{ele: ele}, {count, sum}), do: {count + 1, ele + sum}

  defp mean_elevation({0, _sum}), do: nil
  defp mean_elevation({count, sum}), do: sum / count

  @doc """
  Shifts `from`'s time by the travel time to `to` at `speed` m/s, forward
  for a positive `factor` and back for a negative one.
  """
  def estimate_time_based_on_speed(%{time: time} = from, to, factor, speed \\ @default_speed) do
    DateTime.add(time, round(distance(from, to) / speed) * factor, :second)
  end

  ## Stray waypoints

  @doc """
  Drops waypoints from the file that don't belong to the trace: those more
  than `:max_distance` meters from every trackpoint, or timed more than
  `:time_margin` seconds before the trace starts or after it ends. Tracking
  apps can save unrelated marked spots in the same file. Waypoints Revix made
  are kept, and a trace without trackpoints is left alone.

  Stops lose their points in processing, so `normalize/2` passes the original
  recording's `{earliest, latest}` times as `:span`.
  """
  def drop_stray_waypoints(%Gpx{} = trace, opts \\ []) do
    max_distance = Keyword.get(opts, :max_distance, @default_max_distance)
    margin_ms = Keyword.get(opts, :time_margin, @default_time_margin) * 1000

    points = trace |> all_trackpoints() |> Enum.to_list()
    span = Keyword.get_lazy(opts, :span, fn -> time_span(points) end)

    keep_waypoints(points, trace, span, max_distance, margin_ms)
  end

  defp keep_waypoints([], trace, _span, _max_distance, _margin_ms), do: trace

  defp keep_waypoints(points, trace, span, max_distance, margin_ms) do
    %{
      trace
      | waypoints:
          Enum.filter(trace.waypoints, &belongs?(&1, points, span, max_distance, margin_ms))
    }
  end

  defp time_span(points) do
    points
    |> Enum.min_max_by(& &1.time, DateTime, fn -> nil end)
    |> times()
  end

  defp times(nil), do: nil
  defp times({earliest, latest}), do: {earliest.time, latest.time}

  defp belongs?(%Waypoint{kind: :marked} = waypoint, points, span, max_distance, margin_ms) do
    within_span?(waypoint.time, span, margin_ms) and
      Enum.any?(points, &(distance(&1, waypoint) <= max_distance))
  end

  defp belongs?(_waypoint, _points, _span, _max_distance, _margin_ms), do: true

  defp within_span?(nil, _span, _margin_ms), do: true

  defp within_span?(time, {earliest, latest}, margin_ms) do
    DateTime.diff(earliest, time, :millisecond) <= margin_ms and
      DateTime.diff(time, latest, :millisecond) <= margin_ms
  end

  defp all_trackpoints(trace) do
    Stream.flat_map(trace.tracks, fn track ->
      Stream.flat_map(track.segments, & &1.trackpoints)
    end)
  end

  ## Endpoints

  @doc """
  Adds a `:start` waypoint at the first trackpoint and an `:end` waypoint at
  the last, unless the trace already has a waypoint within `:radius` meters
  of it: a detected stop, or a waypoint from the file (tracking apps often
  mark their own start and end). On a loop both ends are in the same place,
  so a waypoint with a time stands in only for the end it is closer to in
  time, ties going to the start; one without a time stands in for both.
  """
  def add_endpoints(%Gpx{} = trace, opts \\ []) do
    radius = Keyword.get(opts, :radius, @default_radius)

    trackpoints = all_trackpoints(trace)
    first = Enum.at(trackpoints, 0)
    last = last_of(trackpoints)

    start = endpoint({first, last}, "Start", :start, trace.waypoints, radius)
    finish = endpoint({last, first}, "End", :end, trace.waypoints, radius)

    %{trace | waypoints: start ++ trace.waypoints ++ finish}
  end

  defp last_of(stream), do: Enum.reduce(stream, nil, fn point, _ -> point end)

  defp endpoint({nil, _other}, _name, _kind, _waypoints, _radius), do: []

  defp endpoint({point, other}, name, kind, waypoints, radius) do
    waypoints
    |> Enum.any?(&(distance(&1, point) < radius and stands_in?(&1, kind, point, other)))
    |> endpoint_waypoint(point, name, kind)
  end

  # An untimed waypoint at an end stands in for it; a timed one (every stop
  # is timed) only when it is nearer in time to this end than to the other.
  # A recording gap is never an endpoint.
  defp stands_in?(%Waypoint{kind: :gap}, _kind, _point, _other), do: false
  defp stands_in?(%Waypoint{time: nil}, _kind, _point, _other), do: true

  defp stands_in?(%Waypoint{time: time}, kind, point, other) do
    nearer_in_time?(kind, time_apart(time, point.time), time_apart(time, other.time))
  end

  defp time_apart(a, b), do: abs(DateTime.diff(a, b, :millisecond))

  defp nearer_in_time?(:start, here, there), do: here <= there
  defp nearer_in_time?(:end, here, there), do: here < there

  defp endpoint_waypoint(true, _point, _name, _kind), do: []

  defp endpoint_waypoint(false, point, name, kind) do
    [
      %Waypoint{
        name: name,
        kind: kind,
        lat: point.lat,
        lon: point.lon,
        ele: point.ele,
        time: point.time
      }
    ]
  end

  defp distance(point1, point2), do: Haversine.distance(coordinates(point1), coordinates(point2))

  defp coordinates(%{lon: lon, lat: lat}), do: {lon, lat}
end
