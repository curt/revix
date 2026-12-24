defmodule Revix.Traces.ProcessorTest do
  use ExUnit.Case, async: true

  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint, Waypoint}
  alias Revix.Traces.GpxParser
  alias Revix.Traces.Processor

  @now ~U[2026-05-08 14:00:00Z]
  @fixtures Path.expand("../../support/fixtures/traces", __DIR__)

  defp at(seconds), do: DateTime.add(@now, seconds)

  defp pt(lat, lon, seconds \\ 0, ele \\ nil),
    do: %Trackpoint{lat: lat, lon: lon, time: at(seconds), ele: ele}

  defp trace_of(segments, waypoints \\ []) do
    %Gpx{
      name: "Walk",
      tracks: [%Track{name: "Loop", segments: Enum.map(segments, &%Segment{trackpoints: &1})}],
      waypoints: waypoints
    }
  end

  describe "golden output" do
    # walk_with_stops.expected.exs was produced by running Klaxon's original
    # Klaxon.Traces.Processor (preprocess_trace |> process_trace) on the same
    # fixture. Revix must reproduce it exactly.
    test "matches Klaxon's processor on a recorded walk" do
      {expected, _} = Code.eval_file(Path.join(@fixtures, "walk_with_stops.expected.exs"))
      {:ok, gpx} = GpxParser.parse_file(Path.join(@fixtures, "walk_with_stops.gpx"))

      processed = gpx |> Processor.preprocess_trace() |> Processor.process_trace()

      actual_tracks =
        Enum.map(processed.tracks, fn track ->
          Enum.map(track.segments, fn segment ->
            Enum.map(segment.trackpoints, &{&1.lat, &1.lon, &1.ele, &1.time})
          end)
        end)

      actual_waypoints =
        Enum.map(
          processed.waypoints,
          &%{name: &1.name, lat: &1.lat, lon: &1.lon, ele: &1.ele, time: &1.time}
        )

      assert Enum.map(actual_tracks, fn t -> Enum.map(t, &length/1) end) ==
               Enum.map(expected.tracks, fn t -> Enum.map(t, &length/1) end)

      assert actual_tracks == expected.tracks
      assert actual_waypoints == expected.waypoints
    end
  end

  describe "preprocess_trace/2" do
    test "keeps an empty trace" do
      assert %Gpx{tracks: [], waypoints: []} = Processor.preprocess_trace(%Gpx{})
    end

    test "keeps the name, track names, and waypoints" do
      waypoint = %Waypoint{name: "Bench", lat: 40.0, lon: -105.0, kind: :marked}
      trace = trace_of([[pt(40.2, -105.2, 0), pt(40.1, -105.1, 1200)]], [waypoint])

      assert %Gpx{
               name: "Walk",
               tracks: [%Track{name: "Loop", segments: [%Segment{trackpoints: [_, _]}]}],
               waypoints: [^waypoint]
             } = Processor.preprocess_trace(trace)
    end

    test "thins each segment with the time and distance gaps" do
      trace = trace_of([[pt(40.1, -105.1, 0), pt(40.1, -105.1, 2), pt(40.1, -105.1, 4)]])

      assert %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: points}]}]} =
               Processor.preprocess_trace(trace, time_gap: 5, distance_gap: 10)

      assert Enum.map(points, & &1.time) == [at(0), at(4)]
    end

    test "uses 5 second and 5 meter gaps by default" do
      # 4 m apart and 4 s apart: dropped. The last point is always kept.
      trace =
        trace_of([
          [
            pt(40.0, -105.0, 0),
            pt(40.000036, -105.0, 4),
            pt(40.000036, -105.0, 5),
            pt(40.0, -105.0, 6)
          ]
        ])

      assert %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: points}]}]} =
               Processor.preprocess_trace(trace)

      assert Enum.map(points, & &1.time) == [at(0), at(5), at(6)]
    end
  end

  describe "filter_trackpoints/3" do
    test "keeps an empty list" do
      assert [] = Processor.filter_trackpoints([], 5, 10) |> Enum.to_list()
    end

    test "keeps a lone trackpoint" do
      point = pt(40.1, -105.1)
      assert [^point] = Processor.filter_trackpoints([point], 5, 10) |> Enum.to_list()
    end

    test "keeps the last trackpoint even if it misses both gaps" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 2)]
      assert ^points = Processor.filter_trackpoints(points, 5, 10) |> Enum.to_list()
    end

    test "drops a trackpoint that misses both gaps" do
      [first, _, last] = points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 2), pt(40.1, -105.1, 4)]
      assert [^first, ^last] = Processor.filter_trackpoints(points, 5, 10) |> Enum.to_list()
    end

    test "keeps a trackpoint that meets the time gap" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 6), pt(40.1, -105.1, 7)]
      assert ^points = Processor.filter_trackpoints(points, 5, 10) |> Enum.to_list()
    end

    test "keeps a trackpoint exactly at the time gap" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 5), pt(40.1, -105.1, 6)]
      assert ^points = Processor.filter_trackpoints(points, 5, 10) |> Enum.to_list()
    end

    test "keeps a trackpoint that meets the distance gap" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.2, 2), pt(40.1, -105.2, 4)]
      assert ^points = Processor.filter_trackpoints(points, 5, 10) |> Enum.to_list()
    end

    test "measures gaps from the last kept trackpoint, not the previous one" do
      # Each step is 3 s, but 6 s separate the first and third points.
      [a, _b, c, _d, e] =
        points = Enum.map(0..4, &pt(40.1, -105.1, &1 * 3))

      assert [^a, ^c, ^e] = Processor.filter_trackpoints(points, 5, 10) |> Enum.to_list()
    end

    test "does not repeat a last trackpoint that was already kept" do
      [a, b] = points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 9)]
      assert [^a, ^b] = Processor.filter_trackpoints(points, 5, 10) |> Enum.to_list()
    end
  end

  describe "process_trace/2" do
    test "keeps an empty trace" do
      assert %Gpx{tracks: [], waypoints: []} = Processor.process_trace(%Gpx{})
    end

    test "keeps trackpoints and marked waypoints when nothing stops" do
      marked = %Waypoint{name: "Bench", lat: 40.1, lon: -105.1, time: @now}
      trace = trace_of([[pt(40.2, -105.2, 0), pt(40.1, -105.1, 1200)]], [marked])

      assert %Gpx{
               name: "Walk",
               tracks: [%Track{segments: [%Segment{trackpoints: [_, _]}]}],
               waypoints: [^marked]
             } = Processor.process_trace(trace)
    end

    test "drops track names" do
      trace = trace_of([[pt(40.2, -105.2, 0), pt(40.1, -105.1, 1200)]])
      assert %Gpx{tracks: [%Track{name: nil}]} = Processor.process_trace(trace)
    end

    test "an obvious stop splits the segment and adds a stop waypoint after the marked ones" do
      marked = %Waypoint{name: "Bench", lat: 40.1, lon: -105.1, time: @now}

      trace =
        trace_of(
          [
            [
              pt(40.2, -105.2, 0),
              pt(40.1, -105.1, 200),
              pt(40.1, -105.1, 3200),
              pt(40.0, -105.0, 3400)
            ]
          ],
          [marked]
        )

      assert %Gpx{tracks: [%Track{segments: [first, _second]}], waypoints: [^marked, stop]} =
               Processor.process_trace(trace)

      assert length(first.trackpoints) == 2
      assert %Waypoint{name: "Stop", kind: :stop} = stop
    end

    test "processes every segment of every track, keeping their order" do
      trace = %Gpx{
        tracks: [
          %Track{
            segments: [
              %Segment{trackpoints: [pt(40.0, -105.0, 0)]},
              %Segment{trackpoints: [pt(41.0, -105.0, 10)]}
            ]
          },
          %Track{segments: [%Segment{trackpoints: [pt(42.0, -105.0, 20)]}]}
        ]
      }

      assert %Gpx{
               tracks: [
                 %Track{
                   segments: [
                     %Segment{trackpoints: [%{lat: 40.0}]},
                     %Segment{trackpoints: [%{lat: 41.0}]}
                   ]
                 },
                 %Track{segments: [%Segment{trackpoints: [%{lat: 42.0}]}]}
               ]
             } = Processor.process_trace(trace)
    end

    test "collects stop waypoints from every segment in order" do
      stop_at = fn lat, offset ->
        [
          pt(lat, -105.0, offset),
          pt(lat, -105.0, offset + 400),
          pt(lat + 0.01, -105.0, offset + 500)
        ]
      end

      trace = %Gpx{
        tracks: [
          %Track{segments: [%Segment{trackpoints: stop_at.(40.0, 0)}]},
          %Track{segments: [%Segment{trackpoints: stop_at.(41.0, 1000)}]}
        ]
      }

      assert %Gpx{waypoints: [%Waypoint{lat: lat1}, %Waypoint{lat: lat2}]} =
               Processor.process_trace(trace)

      assert_in_delta lat1, 40.0, 1.0e-9
      assert_in_delta lat2, 41.0, 1.0e-9
    end
  end

  describe "process_trackpoints/2" do
    test "keeps an empty list" do
      assert {[], []} = Processor.process_trackpoints([])
    end

    test "returns a single trackpoint" do
      point = pt(40.1, -105.1)
      assert {[[^point]], []} = Processor.process_trackpoints([point])
    end

    test "correctly handles an obvious stop" do
      trackpoints = [
        pt(40.1, -105.1, 0),
        pt(40.15, -105.15, 200),
        pt(40.2, -105.2, 400),
        pt(40.2, -105.2, 2400),
        pt(40.25, -105.25, 2600),
        pt(40.3, -105.3, 2800)
      ]

      {[before_stop, after_stop], [waypoint]} =
        Processor.process_trackpoints(trackpoints, radius: 0.1, duration: 800, speed: 100.0)

      assert [%{lat: 40.1, lon: -105.1, time: t0}, %{lat: 40.15, lon: -105.15}, assumed_in] =
               before_stop

      assert t0 == @now
      assert {assumed_in.lat, assumed_in.lon} == {40.2, -105.2}
      assert DateTime.compare(assumed_in.time, at(200)) == :gt

      assert [assumed_out, %{lat: 40.25, lon: -105.25}, %{lat: 40.3}] = after_stop
      assert {assumed_out.lat, assumed_out.lon} == {40.2, -105.2}
      assert DateTime.compare(assumed_out.time, at(2600)) == :lt

      assert %Waypoint{name: "Stop", kind: :stop, lat: 40.2, lon: -105.2, ele: nil} = waypoint
      assert waypoint.time == at(1400)
    end

    test "uses a 50 m radius and a 5 minute dwell by default" do
      dwell = fn seconds ->
        [
          pt(40.0, -105.0, 0),
          pt(40.0001, -105.0, 100),
          pt(40.0002, -105.0, seconds),
          pt(40.01, -105.0, seconds + 60)
        ]
      end

      # The dwell is measured from the stop's second point (100 s), not its first.
      assert {_, [%Waypoint{}]} = Processor.process_trackpoints(dwell.(400))
      assert {_, []} = Processor.process_trackpoints(dwell.(399))
      # 60 m apart is not a stop
      assert {_, []} =
               Processor.process_trackpoints([
                 pt(40.0, -105.0, 0),
                 pt(40.00054, -105.0, 400),
                 pt(40.01, -105.0, 500)
               ])
    end

    test "assumes 1.4 m/s when estimating travel to and from a stop" do
      trackpoints = [
        pt(40.0, -105.0, 0),
        pt(40.001, -105.0, 100),
        pt(40.001, -105.0, 500),
        pt(40.002, -105.0, 600)
      ]

      {[[_, assumed_in], [assumed_out, _]], [_]} =
        Processor.process_trackpoints(trackpoints, radius: 10.0)

      assert assumed_in.time ==
               at(0 + round(Haversine.distance({-105.0, 40.0}, {-105.0, 40.001}) / 1.4))

      assert assumed_out.time ==
               at(600 - round(Haversine.distance({-105.0, 40.002}, {-105.0, 40.001}) / 1.4))
    end

    test "accepts an integer radius" do
      assert {[[_]], []} = Processor.process_trackpoints([pt(40.1, -105.1)], radius: 50)
    end
  end

  describe "chunk_trackpoints_by_radius/2" do
    test "returns nothing for nothing" do
      assert [] = Processor.chunk_trackpoints_by_radius([], 0.1) |> Enum.to_list()
    end

    test "uses a 50 m radius by default" do
      near = [pt(40.0, -105.0, 0), pt(40.0004, -105.0, 1)]
      far = [pt(40.0, -105.0, 0), pt(40.0005, -105.0, 1)]

      assert [{:go, []}, {:stop, _}] =
               near |> Processor.chunk_trackpoints_by_radius() |> Enum.to_list()

      assert [{:go, _}] = far |> Processor.chunk_trackpoints_by_radius() |> Enum.to_list()
    end

    test "a single go chunk when every point moves" do
      points = [pt(40.1, -105.1), pt(40.2, -105.2), pt(40.3, -105.3), pt(40.4, -105.4)]

      assert [{:go, ^points}] =
               Processor.chunk_trackpoints_by_radius(points, 0.1) |> Enum.to_list()
    end

    test "go then stop" do
      [a, b, c, d] =
        points = [
          pt(40.1, -105.1, 0),
          pt(40.2, -105.2, 1),
          pt(40.2, -105.2, 2),
          pt(40.2, -105.2, 3)
        ]

      # The stop opens with [previous, current] and is reversed at the end,
      # so its first two points come out swapped: [c, b, d]. Klaxon quirk.
      assert [{:go, [^a]}, {:stop, [^c, ^b, ^d]}] =
               Processor.chunk_trackpoints_by_radius(points, 0.1) |> Enum.to_list()
    end

    test "go, stop, go" do
      [a, b, c, d] =
        points = [
          pt(40.1, -105.1, 0),
          pt(40.2, -105.2, 1),
          pt(40.2, -105.2, 2),
          pt(40.3, -105.3, 3)
        ]

      assert [{:go, [^a]}, {:stop, [^c, ^b]}, {:go, [^d]}] =
               Processor.chunk_trackpoints_by_radius(points, 0.1) |> Enum.to_list()
    end

    test "emits an empty go group when the trace starts stopped" do
      [a, b] = points = [pt(40.2, -105.2, 0), pt(40.2, -105.2, 1)]

      assert [{:go, []}, {:stop, [^b, ^a]}] =
               Processor.chunk_trackpoints_by_radius(points, 0.1) |> Enum.to_list()
    end

    test "measures a stop from its anchor, the point that opened it" do
      # b opens the stop anchored at b (10 m from a); c is 8 m from b but 18 m from a.
      a = pt(40.0, -105.0, 0)
      b = pt(40.00009, -105.0, 1)
      c = pt(40.00016, -105.0, 2)
      d = pt(40.00027, -105.0, 3)

      assert [{:go, []}, {:stop, [^b, ^a, ^c]}, {:go, [^d]}] =
               Processor.chunk_trackpoints_by_radius([a, b, c, d], 15.0) |> Enum.to_list()
    end

    test "a point exactly at the radius is not within it" do
      a = pt(40.0, -105.0, 0)
      b = pt(40.0001, -105.0, 1)
      radius = Haversine.distance({-105.0, 40.0}, {-105.0, 40.0001})

      assert [{:go, [^a, ^b]}] =
               Processor.chunk_trackpoints_by_radius([a, b], radius) |> Enum.to_list()
    end
  end

  describe "remap_trackpoint_groups_by_duration/2" do
    test "returns nothing for nothing" do
      assert [] = Processor.remap_trackpoint_groups_by_duration([], 300) |> Enum.to_list()
    end

    test "uses a 5 minute dwell by default" do
      long = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 300)]
      short = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 299)]

      assert [{:stop, _}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, long}]) |> Enum.to_list()

      assert [{:go, _}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, short}]) |> Enum.to_list()
    end

    test "keeps a go group" do
      group = {:go, [pt(40.1, -105.1), pt(40.2, -105.2)]}

      assert [^group] =
               Processor.remap_trackpoint_groups_by_duration([group], 300) |> Enum.to_list()
    end

    test "a one-point stop becomes go" do
      points = [pt(40.1, -105.1)]

      assert [{:go, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 1200)
               |> Enum.to_list()
    end

    test "a short stop becomes go" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 800)]

      assert [{:go, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 1200)
               |> Enum.to_list()
    end

    test "a long enough stop stays a stop" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 400), pt(40.1, -105.1, 800)]

      assert [{:stop, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 600)
               |> Enum.to_list()
    end

    test "a stop exactly as long as the duration stays a stop" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 600)]

      assert [{:stop, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 600)
               |> Enum.to_list()
    end

    test "measures a stop from its first point to its last, whatever their order" do
      points = [pt(40.1, -105.1, 600), pt(40.1, -105.1, 0)]

      assert [{:stop, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 600)
               |> Enum.to_list()
    end

    test "remaps every short group to go" do
      groups = [
        {:go, [pt(40.1, -105.1), pt(40.2, -105.2)]},
        {:stop, [pt(40.4, -105.4)]},
        {:go, [pt(40.5, -105.5)]}
      ]

      results = Processor.remap_trackpoint_groups_by_duration(groups, 600) |> Enum.to_list()
      assert Enum.map(results, &elem(&1, 0)) == [:go, :go, :go]
    end
  end

  describe "recombine_trackpoint_groups_by_type/1" do
    test "returns nothing for nothing" do
      assert [] = Processor.recombine_trackpoint_groups_by_type([]) |> Enum.to_list()

      assert [] =
               Processor.recombine_trackpoint_groups_by_type(Stream.map([], & &1))
               |> Enum.to_list()
    end

    test "joins neighbouring groups of the same type in order" do
      [a, b, c, d, e] = Enum.map(1..5, &pt(40.0 + &1 / 10, -105.0))

      groups = [{:go, [a, b]}, {:go, [c]}, {:stop, [d]}, {:stop, [e]}, {:go, [a]}]

      assert [{:go, [^a, ^b, ^c]}, {:stop, [^d, ^e]}, {:go, [^a]}] =
               Processor.recombine_trackpoint_groups_by_type(groups) |> Enum.to_list()
    end
  end

  describe "apply_centerpoint_to_stop_groups/1" do
    test "adds the spherical center to stop groups only" do
      stop_points = [pt(40.1, -105.1), pt(40.2, -105.2), pt(40.3, -105.3)]
      go = {:go, [pt(40.4, -105.4)]}

      assert [{:stop, ^stop_points, {lon, lat}}, ^go] =
               Processor.apply_centerpoint_to_stop_groups([{:stop, stop_points}, go])
               |> Enum.to_list()

      assert {lon, lat} == Processor.center_of_trackpoints(stop_points)
    end
  end

  describe "center_of_trackpoints/1" do
    test "returns {lon, lat} of the mean unit vector" do
      {lon, lat} =
        Processor.center_of_trackpoints([pt(40.1, -105.1), pt(40.2, -105.2), pt(40.3, -105.3)])

      assert_in_delta lon, -105.2, 0.001
      assert_in_delta lat, 40.2, 0.001
    end

    test "returns a lone point unchanged" do
      {lon, lat} = Processor.center_of_trackpoints([pt(40.2, -105.2)])
      assert_in_delta lon, -105.2, 1.0e-12
      assert_in_delta lat, 40.2, 1.0e-12
    end

    test "averages across the antimeridian" do
      {lon, _lat} = Processor.center_of_trackpoints([pt(0.0, 179.0), pt(0.0, -179.0)])
      assert_in_delta abs(lon), 180.0, 1.0e-9
    end
  end

  describe "estimate_time_based_on_speed/4" do
    test "moves forward by distance over speed" do
      from = pt(40.1, -105.1, 0)
      to = %{lat: 40.2, lon: -105.2}
      seconds = round(Haversine.distance({-105.1, 40.1}, {-105.2, 40.2}) / 2.0)

      assert Processor.estimate_time_based_on_speed(from, to, 1, 2.0) == at(seconds)
    end

    test "moves back with a negative factor" do
      from = pt(40.1, -105.1, 0)
      to = %{lat: 40.2, lon: -105.2}
      seconds = round(Haversine.distance({-105.1, 40.1}, {-105.2, 40.2}) / 2.0)

      assert Processor.estimate_time_based_on_speed(from, to, -1, 2.0) == at(-seconds)
    end
  end

  describe "apply_assumed_trackpoints/3" do
    setup do
      groups = [
        {:go, [pt(40.1, -105.1, 0), pt(40.14, -105.14, 200), pt(40.17, -105.17, 400)]},
        {:stop, [pt(40.2, -105.2, 2400)], {-105.2, 40.2}},
        {:go, [pt(40.23, -105.23, 4400), pt(40.26, -105.26, 4600), pt(40.3, -105.3, 4800)]}
      ]

      %{groups: groups}
    end

    test "forward: appends the stop center to the go group before a stop", %{groups: groups} do
      [{:go, before}, stop, after_go] = Processor.apply_assumed_trackpoints(groups, 1, 1.4)

      assert stop == Enum.at(groups, 1)
      assert after_go == Enum.at(groups, 2)
      assert [_, _, last_real, assumed] = before
      assert %Trackpoint{lat: 40.2, lon: -105.2, ele: nil} = assumed

      assert assumed.time ==
               Processor.estimate_time_based_on_speed(
                 last_real,
                 %{lat: 40.2, lon: -105.2},
                 1,
                 1.4
               )
    end

    test "backward: prepends the stop center to the go group after a stop", %{groups: groups} do
      [{:go, after_go}, _stop, _before] =
        groups |> Enum.reverse() |> Processor.apply_assumed_trackpoints(-1, 1.4)

      assert [assumed, first_real, _, _] = after_go
      assert %Trackpoint{lat: 40.2, lon: -105.2} = assumed

      assert assumed.time ==
               Processor.estimate_time_based_on_speed(
                 first_real,
                 %{lat: 40.2, lon: -105.2},
                 -1,
                 1.4
               )
    end

    test "leaves an empty go group alone" do
      groups = [{:go, []}, {:stop, [pt(40.2, -105.2)], {-105.2, 40.2}}]
      assert ^groups = Processor.apply_assumed_trackpoints(groups, 1, 1.4)
    end

    test "leaves a go group alone when another go follows" do
      groups = [{:go, [pt(40.1, -105.1)]}, {:go, [pt(40.2, -105.2)]}]
      assert ^groups = Processor.apply_assumed_trackpoints(groups, 1, 1.4)
    end

    test "uses 1.4 m/s by default", %{groups: groups} do
      assert Processor.apply_assumed_trackpoints(groups, 1) ==
               Processor.apply_assumed_trackpoints(groups, 1, 1.4)
    end
  end

  describe "filter_go_groups/1 and filter_stop_groups/1" do
    setup do
      %{
        go: {:go, [pt(40.1, -105.1)]},
        stop: {:stop, [pt(40.1, -105.1)], {-105.1, 40.1}},
        bare_stop: {:stop, [pt(40.2, -105.2)]}
      }
    end

    test "go groups", %{go: go, stop: stop, bare_stop: bare_stop} do
      assert [] = Processor.filter_go_groups([]) |> Enum.to_list()
      assert [^go] = Processor.filter_go_groups([go, stop, bare_stop]) |> Enum.to_list()
    end

    test "stop groups, with or without a center", %{go: go, stop: stop, bare_stop: bare_stop} do
      assert [] = Processor.filter_stop_groups([]) |> Enum.to_list()

      assert [^stop, ^bare_stop] =
               Processor.filter_stop_groups([go, stop, bare_stop]) |> Enum.to_list()
    end
  end

  describe "datetime_of_trackpoints/1" do
    test "is halfway from the first point to the last, in whole seconds" do
      assert Processor.datetime_of_trackpoints([
               pt(40.0, -105.0, 0),
               pt(40.0, -105.0, 99),
               pt(40.0, -105.0, 7)
             ]) ==
               at(3)
    end
  end

  describe "elevation_of_trackpoints/1" do
    test "nil for an empty list" do
      assert Processor.elevation_of_trackpoints([]) == nil
    end

    test "nil when no point has an elevation" do
      assert Processor.elevation_of_trackpoints([pt(40.1, -105.1)]) == nil
    end

    test "the elevation of a single point" do
      assert Processor.elevation_of_trackpoints([pt(40.1, -105.1, 0, 100.0)]) == 100.0
    end

    test "the mean of the points that have one" do
      points = [
        pt(40.1, -105.1, 0, 100.0),
        pt(40.2, -105.2, 0, nil),
        pt(40.3, -105.3, 0, 100.0),
        pt(40.3, -105.3, 0, 190.0)
      ]

      assert Processor.elevation_of_trackpoints(points) == 130.0
    end
  end

  describe "add_endpoints/2" do
    test "adds Start and End at the first and last trackpoints" do
      first = pt(40.0, -105.0, 0, 1600.0)
      last = pt(40.1, -105.0, 900, 1700.0)

      trace = %Gpx{
        tracks: [
          %Track{
            segments: [
              %Segment{trackpoints: []},
              %Segment{trackpoints: [first, pt(40.05, -105.0, 450)]}
            ]
          },
          %Track{segments: [%Segment{trackpoints: [last]}, %Segment{trackpoints: []}]}
        ],
        waypoints: [%Waypoint{name: "Bench", lat: 40.05, lon: -105.0, kind: :marked}]
      }

      assert %Gpx{waypoints: [start, %Waypoint{name: "Bench"}, finish]} =
               Processor.add_endpoints(trace)

      assert start == %Waypoint{
               name: "Start",
               kind: :start,
               lat: 40.0,
               lon: -105.0,
               ele: 1600.0,
               time: at(0)
             }

      assert finish == %Waypoint{
               name: "End",
               kind: :end,
               lat: 40.1,
               lon: -105.0,
               ele: 1700.0,
               time: at(900)
             }
    end

    test "skips an endpoint that sits within the radius of a stop" do
      trace =
        trace_of(
          [[pt(40.0, -105.0, 0), pt(40.1, -105.0, 900)]],
          [%Waypoint{name: "Stop", kind: :stop, lat: 40.0002, lon: -105.0}]
        )

      assert %Gpx{waypoints: [%Waypoint{kind: :stop}, %Waypoint{kind: :end}]} =
               Processor.add_endpoints(trace)
    end

    test "keeps an endpoint beyond the radius of a stop" do
      trace =
        trace_of(
          [[pt(40.0, -105.0, 0), pt(40.1, -105.0, 900)]],
          [%Waypoint{name: "Stop", kind: :stop, lat: 40.0005, lon: -105.0}]
        )

      assert %Gpx{
               waypoints: [%Waypoint{kind: :start}, %Waypoint{kind: :stop}, %Waypoint{kind: :end}]
             } =
               Processor.add_endpoints(trace)
    end

    test "uses the file's own start and end waypoints instead of adding them" do
      trace =
        trace_of(
          [[pt(40.0, -105.0, 0), pt(40.1, -105.0, 900)]],
          [
            %Waypoint{name: "Start", kind: :marked, lat: 40.0001, lon: -105.0, time: at(0)},
            %Waypoint{name: "Finish", kind: :marked, lat: 40.1, lon: -105.0001, time: at(900)}
          ]
        )

      assert %Gpx{
               waypoints: [
                 %Waypoint{name: "Start", kind: :marked},
                 %Waypoint{name: "Finish", kind: :marked}
               ]
             } =
               Processor.add_endpoints(trace)
    end

    test "adds an endpoint when the file's waypoint is beyond the radius" do
      trace =
        trace_of(
          [[pt(40.0, -105.0, 0), pt(40.1, -105.0, 900)]],
          [%Waypoint{name: "Trailhead", kind: :marked, lat: 40.0005, lon: -105.0, time: at(0)}]
        )

      assert %Gpx{
               waypoints: [
                 %Waypoint{kind: :start},
                 %Waypoint{name: "Trailhead"},
                 %Waypoint{kind: :end}
               ]
             } =
               Processor.add_endpoints(trace)
    end

    test "on a loop, a timed waypoint stands in only for the end it is closer to in time" do
      loop = [pt(40.0, -105.0, 0), pt(40.01, -105.0, 450), pt(40.0, -105.0001, 900)]

      started =
        trace_of([loop], [
          %Waypoint{name: "Start", kind: :marked, lat: 40.0, lon: -105.0, time: at(10)}
        ])

      finished =
        trace_of([loop], [
          %Waypoint{name: "Finish", kind: :marked, lat: 40.0, lon: -105.0, time: at(890)}
        ])

      assert %Gpx{waypoints: [%Waypoint{name: "Start"}, %Waypoint{kind: :end}]} =
               Processor.add_endpoints(started)

      assert %Gpx{waypoints: [%Waypoint{kind: :start}, %Waypoint{name: "Finish"}]} =
               Processor.add_endpoints(finished)
    end

    test "on a loop that ends with a stop, the stop stands in only for the end" do
      loop = [pt(40.0, -105.0, 0), pt(40.01, -105.0, 450), pt(40.0, -105.0, 900)]
      stop = %Waypoint{name: "Stop", kind: :stop, lat: 40.0001, lon: -105.0, time: at(1100)}

      assert %Gpx{waypoints: [%Waypoint{kind: :start}, %Waypoint{kind: :stop}]} =
               Processor.add_endpoints(trace_of([loop], [stop]))
    end

    test "a waypoint exactly halfway in time stands in for the start" do
      loop = [pt(40.0, -105.0, 0), pt(40.01, -105.0, 450), pt(40.0, -105.0, 900)]

      trace =
        trace_of([loop], [
          %Waypoint{name: "Here", kind: :marked, lat: 40.0, lon: -105.0, time: at(450)}
        ])

      assert %Gpx{waypoints: [%Waypoint{name: "Here"}, %Waypoint{kind: :end}]} =
               Processor.add_endpoints(trace)
    end

    test "an untimed waypoint stands in for whichever end it sits at" do
      loop = [pt(40.0, -105.0, 0), pt(40.01, -105.0, 450), pt(40.0, -105.0, 900)]

      trace =
        trace_of([loop], [%Waypoint{name: "Car park", kind: :marked, lat: 40.0, lon: -105.0}])

      assert %Gpx{waypoints: [%Waypoint{name: "Car park"}]} = Processor.add_endpoints(trace)
    end

    test "a waypoint exactly at the radius from an endpoint does not stand in for it" do
      radius = Haversine.distance({-105.0, 40.0}, {-105.0, 40.0005})

      trace =
        trace_of(
          [[pt(40.0, -105.0, 0), pt(40.1, -105.0, 900)]],
          [%Waypoint{name: "Gate", kind: :marked, lat: 40.0005, lon: -105.0, time: at(0)}]
        )

      assert %Gpx{waypoints: [%Waypoint{kind: :start}, _, %Waypoint{kind: :end}]} =
               Processor.add_endpoints(trace, radius: radius)
    end

    test "honours a custom radius" do
      trace =
        trace_of(
          [[pt(40.0, -105.0, 0), pt(40.1, -105.0, 900)]],
          [%Waypoint{name: "Stop", kind: :stop, lat: 40.0005, lon: -105.0}]
        )

      assert %Gpx{waypoints: [%Waypoint{kind: :stop}, %Waypoint{kind: :end}]} =
               Processor.add_endpoints(trace, radius: 100.0)
    end

    test "leaves a trace without trackpoints alone" do
      trace = %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: []}]}]}
      assert ^trace = Processor.add_endpoints(trace)
    end
  end

  describe "drop_stray_waypoints/2" do
    # One meter of latitude, in degrees, near 40°N.
    @meter 1 / 111_320

    defp walk, do: [[pt(40.0, -105.0, 0), pt(40.01, -105.0, 600), pt(40.02, -105.0, 1200)]]

    defp marked(name, lat, seconds),
      do: %Waypoint{
        name: name,
        kind: :marked,
        lat: lat,
        lon: -105.0,
        time: seconds && at(seconds)
      }

    defp kept(waypoints, opts \\ []) do
      walk()
      |> trace_of(waypoints)
      |> Processor.drop_stray_waypoints(opts)
      |> Map.fetch!(:waypoints)
      |> Enum.map(& &1.name)
    end

    test "drops file waypoints more than a kilometer from every trackpoint" do
      assert kept([
               marked("Beside the track", 40.01 + 900 * @meter, 600),
               marked("Across town", 40.02 + 1100 * @meter, 600)
             ]) == ["Beside the track"]
    end

    test "keeps a waypoint exactly a kilometer from the track" do
      km = Haversine.distance({-105.0, 40.02}, {-105.0, 40.03})
      assert kept([marked("Edge", 40.03, 600)], max_distance: km) == ["Edge"]
      assert kept([marked("Edge", 40.03, 600)], max_distance: km - 0.01) == []
    end

    test "drops file waypoints timed more than 15 minutes outside the trace" do
      assert kept([
               marked("Just before", 40.0, -900),
               marked("Too early", 40.0, -901),
               marked("Just after", 40.02, 1200 + 900),
               marked("Too late", 40.02, 1200 + 901)
             ]) == ["Just before", "Just after"]
    end

    test "takes the time span from every track, whatever their order" do
      trace = %Gpx{
        tracks: [
          %Track{
            segments: [%Segment{trackpoints: [pt(40.0, -105.0, 7200), pt(40.01, -105.0, 7800)]}]
          },
          %Track{segments: [%Segment{trackpoints: [pt(40.0, -105.0, 0), pt(40.01, -105.0, 600)]}]}
        ],
        waypoints: [marked("Morning", 40.0, 0), marked("Afternoon", 40.0, 7800)]
      }

      assert Enum.map(Processor.drop_stray_waypoints(trace).waypoints, & &1.name) == [
               "Morning",
               "Afternoon"
             ]
    end

    test "compares times chronologically, across a month boundary" do
      points = [
        %Trackpoint{lat: 40.0, lon: -105.0, time: ~U[2026-05-31 23:00:00Z]},
        %Trackpoint{lat: 40.0, lon: -105.0, time: ~U[2026-06-01 01:00:00Z]}
      ]

      waypoint = %Waypoint{
        lat: 40.0,
        lon: -105.0,
        time: ~U[2026-06-01 00:00:00Z],
        kind: :marked
      }

      assert %Gpx{waypoints: [^waypoint]} =
               Processor.drop_stray_waypoints(trace_of([points], [waypoint]))
    end

    test "judges an untimed waypoint by distance alone" do
      assert kept([marked("Near", 40.01, nil), marked("Far", 41.0, nil)]) == ["Near"]
    end

    test "honours a custom time margin" do
      assert kept([marked("Early", 40.0, -120)], time_margin: 60) == []
      assert kept([marked("Early", 40.0, -120)], time_margin: 120) == ["Early"]
    end

    test "keeps waypoints Revix made" do
      far_stop = %Waypoint{name: "Stop", kind: :stop, lat: 41.0, lon: -105.0, time: at(-5000)}
      assert kept([far_stop]) == ["Stop"]
    end

    test "leaves a trace without trackpoints alone" do
      trace = %Gpx{waypoints: [marked("Lonely", 40.0, 0)]}
      assert Processor.drop_stray_waypoints(trace) == trace
    end
  end

  describe "normalize/2" do
    test "drops stray waypoints before adding endpoints" do
      # Like a tracking app's file: its own Start and End on a loop, plus a
      # waypoint marked far away, hours before.
      loop = [pt(40.0, -105.0, 0), pt(40.01, -105.0, 2700), pt(40.0, -105.00005, 5400)]

      trace =
        trace_of([loop], [
          marked("Start", 40.0, 0),
          %Waypoint{name: "Elsewhere", kind: :marked, lat: 40.0, lon: -104.8, time: at(-7200)},
          marked("End", 40.0, 5400)
        ])

      assert Enum.map(Processor.normalize(trace, gap: 3600).waypoints, & &1.name) == [
               "Start",
               "End"
             ]
    end

    test "a stray waypoint at the start does not stand in for it" do
      walk = [pt(40.0, -105.0, 0), pt(40.01, -105.0, 600)]
      trace = trace_of([walk], [marked("Last week", 40.0, -7 * 86_400)])

      assert Enum.map(Processor.normalize(trace, gap: 3600).waypoints, & &1.kind) == [
               :start,
               :end
             ]
    end

    test "keeps a file waypoint timed during a stop that opens or closes the recording" do
      # An hour in one place, a ten-minute walk, then another hour.
      rest = fn lat, from -> for i <- 0..360, do: pt(lat, -105.0, from + i * 10) end
      walk = for i <- 1..59, do: pt(40.0 + i * 0.0001, -105.0, 3600 + i * 10)

      wpt = fn name, lat, seconds ->
        %Waypoint{name: name, lat: lat, lon: -105.0, time: at(seconds), kind: :marked}
      end

      waypoints = [
        wpt.("Too early", 40.0, -901),
        wpt.("Coffee", 40.0, 60),
        wpt.("Dinner", 40.006, 7740),
        wpt.("Too late", 40.006, 8701)
      ]

      normalized =
        Processor.normalize(trace_of([rest.(40.0, 0) ++ walk ++ rest.(40.006, 4200)], waypoints))

      assert for(%{kind: :marked, name: name} <- normalized.waypoints, do: name) ==
               ["Coffee", "Dinner"]
    end

    test "finds gaps, preprocesses, processes, adds gaps, drops strays, and adds endpoints" do
      {:ok, gpx} = GpxParser.parse_file(Path.join(@fixtures, "walk_with_stops.gpx"))
      gaps = Processor.recording_gaps(gpx)
      opts = [gaps: Enum.map(gaps, &{&1.time, &1.end_time})]

      expected =
        gpx
        |> Processor.preprocess_trace(opts)
        |> Processor.process_trace(opts)
        |> then(&%{&1 | waypoints: &1.waypoints ++ gaps})
        |> Processor.drop_stray_waypoints()
        |> Processor.add_endpoints()

      assert Processor.normalize(gpx) == expected

      # The fixture's three segments are 15 minutes and 2 hours apart.
      assert Enum.map(expected.waypoints, & &1.kind) ==
               [:start, :marked, :stop, :stop, :stop, :gap, :gap]
    end
  end

  describe "boundaries and quirks" do
    # One meter of latitude, in degrees, near 40°N.
    @m 1 / 111_320

    test "keeps a trackpoint exactly at the distance gap" do
      a = pt(40.0, -105.0, 0)
      b = pt(40.001, -105.0, 1)
      c = pt(40.001, -105.0, 2)
      gap = Haversine.distance({-105.0, 40.0}, {-105.0, 40.001})

      assert [^a, ^b, ^c] = Processor.filter_trackpoints([a, b, c], 100, gap) |> Enum.to_list()
    end

    test "a point exactly at the radius from the stop's anchor ends the stop" do
      a = pt(40.0, -105.0, 0)
      anchor = pt(40.0 + @m, -105.0, 1)
      edge = pt(40.0001 + @m, -105.0, 2)
      radius = Haversine.distance({-105.0, anchor.lat}, {-105.0, edge.lat})

      assert [{:go, []}, {:stop, [^anchor, ^a]}, {:go, [^edge]}] =
               Processor.chunk_trackpoints_by_radius([a, anchor, edge], radius) |> Enum.to_list()
    end

    test "a one-point stop becomes go even with a zero duration" do
      points = [pt(40.1, -105.1)]

      assert [{:go, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 0)
               |> Enum.to_list()
    end

    test "a zero factor appends the stop center at the go group's last time" do
      last = pt(40.17, -105.17, 400)

      groups = [
        {:go, [pt(40.1, -105.1, 0), last]},
        {:stop, [pt(40.2, -105.2, 2400)], {-105.2, 40.2}}
      ]

      assert [{:go, [_, ^last, assumed]}, _] = Processor.apply_assumed_trackpoints(groups, 0, 1.4)
      assert %Trackpoint{lat: 40.2, lon: -105.2} = assumed
      assert assumed.time == last.time
    end

    test "points within the same second come out reversed" do
      a = %Trackpoint{lat: 40.0, lon: -105.0, time: ~U[2026-05-08 14:00:00.200Z]}
      b = %Trackpoint{lat: 40.1, lon: -105.0, time: ~U[2026-05-08 14:00:00.700Z]}

      assert {[[^b, ^a]], []} = Processor.process_trackpoints([a, b])
    end

    test "an endpoint exactly at the radius from a stop is kept" do
      stop = %Waypoint{name: "Stop", kind: :stop, lat: 40.0005, lon: -105.0}
      radius = Haversine.distance({-105.0, 40.0}, {-105.0, 40.0005})
      trace = trace_of([[pt(40.0, -105.0, 0), pt(40.1, -105.0, 900)]], [stop])

      assert %Gpx{waypoints: [%Waypoint{kind: :start}, _, %Waypoint{kind: :end}]} =
               Processor.add_endpoints(trace, radius: radius)
    end

    test "normalize passes its radius to the endpoint check" do
      # With radius 100 the stop (b, c, d) centers about 58 m from a: close
      # enough to suppress Start at 100 m, but not at the default 50 m.
      a = pt(40.0, -105.0, 0)
      b = pt(40.0 + 110 * @m, -105.0, 10)
      c = pt(40.0 + 45 * @m, -105.0, 20)
      d = pt(40.0 + 20 * @m, -105.0, 400)
      e = pt(40.0 + 2000 * @m, -105.0, 500)

      trace = trace_of([[a, b, c, d, e]])

      assert %Gpx{waypoints: waypoints} = Processor.normalize(trace, radius: 100.0, gap: 3600)
      assert Enum.map(waypoints, & &1.kind) == [:stop, :end]
      assert_in_delta hd(waypoints).lat, 40.0 + 58.33 * @m, 1 * @m
    end

    test "normalize passes its gaps to preprocessing" do
      points = Enum.map(0..9, &pt(40.0 + &1 * 100 * @m, -105.0, &1 * 60))

      assert %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: [first, last]}]}]} =
               Processor.normalize(trace_of([points]), time_gap: 10_000, distance_gap: 10_000)

      assert {first.time, last.time} == {at(0), at(540)}
    end
  end

  describe "recording gaps" do
    # One meter of latitude, in degrees, near 40°N.
    @m 1 / 111_320

    defp pt_ms(lat, lon, ms),
      do: %Trackpoint{lat: lat, lon: lon, time: DateTime.add(@now, ms, :millisecond)}

    test "a gap of exactly five minutes is not a recording gap" do
      trace = trace_of([[pt(40.0, -105.0, 0), pt(40.0, -105.0, 300)]])

      assert Processor.recording_gaps(trace) == []
    end

    test "a longer gap is one, however far apart its fixes are" do
      before = %{pt(40.0, -105.0, 0) | ele: 1600.0}
      resumed = pt_ms(40.0 + 79.8 * @m, -105.0, 300_500)
      trace = trace_of([[pt(40.0, -105.0001, -10), before, resumed, pt(40.001, -105.0, 310)]])

      assert Processor.recording_gaps(trace) == [
               %Waypoint{
                 name: "Recording gap",
                 kind: :gap,
                 lat: 40.0,
                 lon: -105.0,
                 ele: 1600.0,
                 time: at(0),
                 end_time: resumed.time
               }
             ]
    end

    test "finds every gap, within a segment and between segments" do
      trace =
        trace_of([
          [
            pt(40.0, -105.0, 0),
            pt(40.0, -105.0, 400),
            pt(40.0, -105.0, 401),
            pt(40.0, -105.0, 1000)
          ],
          [pt(40.0, -105.0, 1200), pt(40.0, -105.0, 5000)]
        ])

      assert Enum.map(Processor.recording_gaps(trace), &{&1.time, &1.end_time}) == [
               {at(0), at(400)},
               {at(401), at(1000)},
               {at(1200), at(5000)}
             ]
    end

    test "a pause between segments is a gap" do
      trace = trace_of([[pt(40.0, -105.0, 0), pt(40.0, -105.0, 10)], [pt(40.1, -105.0, 2400)]])

      assert [%Waypoint{lat: 40.0, time: from, end_time: to}] = Processor.recording_gaps(trace)
      assert {from, to} == {at(10), at(2400)}
    end

    test "pairs fixes in time order, whatever the file's order" do
      trace =
        trace_of([
          [pt(40.0, -105.0, 0), pt(40.0, -105.0, 3600), pt(40.0, -105.0, 5)],
          [pt(40.1, -105.0, 3601)]
        ])

      assert Enum.map(Processor.recording_gaps(trace), &{&1.time, &1.end_time}) == [
               {at(5), at(3600)}
             ]
    end

    test "names the waypoints it makes by kind" do
      assert Enum.map([:start, :end, :stop, :gap], &Processor.default_name/1) ==
               ["Start", "End", "Stop", "Recording gap"]
    end

    test "the gap length can be set" do
      trace = trace_of([[pt(40.0, -105.0, 0), pt(40.0, -105.0, 61)]])

      assert [%Waypoint{kind: :gap}] = Processor.recording_gaps(trace, gap: 60)
    end

    test "a gap's time does not count toward a stop's dwell" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 100), pt(40.1, -105.1, 900)]
      gaps = [{at(100), at(900)}]

      assert [{:go, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 300, gaps)
               |> Enum.to_list()
    end

    test "only the part of a gap inside the stop is left out" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 400)]
      gaps = [{at(-1000), at(100)}, {at(390), at(2000)}]

      # 400 s, less 100 s and 10 s of overlap, leaves 290 s.
      assert [{:go, _}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 290.5, gaps)
               |> Enum.to_list()

      assert [{:stop, _}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 290, gaps)
               |> Enum.to_list()
    end

    test "a gap outside the stop takes nothing from it" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 290)]
      gaps = [{at(1000), at(5000)}]

      assert [{:go, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 300, gaps)
               |> Enum.to_list()
    end

    test "a stop recorded long enough stays one despite a gap within it" do
      points = [pt(40.1, -105.1, 0), pt(40.1, -105.1, 300), pt(40.1, -105.1, 2000)]
      gaps = [{at(300), at(2000)}]

      assert [{:stop, ^points}] =
               Processor.remap_trackpoint_groups_by_duration([{:stop, points}], 300, gaps)
               |> Enum.to_list()
    end

    test "normalize marks a gap between nearby fixes but not a stop" do
      walk_in = for i <- 0..10, do: pt(40.0 + i * 20 * @m, -105.0, i * 15)
      [last_in | _] = Enum.reverse(walk_in)
      walk_out = for i <- 1..10, do: pt(last_in.lat + (10 + i * 20) * @m, -105.0, 3600 + i * 15)

      waypoints = Processor.normalize(trace_of([walk_in ++ walk_out])).waypoints

      assert Enum.map(waypoints, & &1.kind) == [:start, :gap, :end]

      assert [%Waypoint{time: time, end_time: end_time}] =
               Enum.filter(waypoints, &(&1.kind == :gap))

      assert {time, end_time} == {at(150), at(3615)}
    end

    test "normalize still finds a continuously recorded stop" do
      walk_in = for i <- 0..10, do: pt(40.0 + i * 20 * @m, -105.0, i * 15)
      dwell = for i <- 1..40, do: pt(40.0 + 200 * @m, -105.0, 150 + i * 10)
      walk_out = for i <- 1..10, do: pt(40.0 + (200 + i * 20) * @m, -105.0, 550 + i * 15)

      kinds =
        Enum.map(
          Processor.normalize(trace_of([walk_in ++ dwell ++ walk_out])).waypoints,
          & &1.kind
        )

      assert kinds == [:start, :stop, :end]
    end

    test "a gap at an end does not stand in for it" do
      gap = %Waypoint{
        name: "Recording gap",
        kind: :gap,
        lat: 40.0,
        lon: -105.0,
        time: at(0),
        end_time: at(400)
      }

      trace = trace_of([[pt(40.0, -105.0, 0), pt(40.01, -105.0, 400)]], [gap])

      assert Enum.map(Processor.add_endpoints(trace).waypoints, & &1.kind) == [:start, :gap, :end]
    end
  end
end
