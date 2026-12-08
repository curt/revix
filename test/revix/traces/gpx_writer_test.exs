defmodule Revix.Traces.GpxWriterTest do
  use ExUnit.Case, async: true

  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint, Waypoint}
  alias Revix.Traces.{GpxParser, GpxWriter, Processor}

  @fixtures Path.expand("../../support/fixtures/traces", __DIR__)

  defp render(gpx), do: gpx |> GpxWriter.stream() |> Enum.join()

  defp point(lat, lon, time, ele \\ nil),
    do: %Trackpoint{lat: lat, lon: lon, time: time, ele: ele}

  describe "stream/1" do
    test "renders a GPX 1.1 document" do
      gpx = %Gpx{
        name: "Walk",
        waypoints: [
          %Waypoint{
            name: "Start",
            kind: :start,
            lat: 40.0,
            lon: -105.0,
            ele: 1600.5,
            time: ~U[2026-05-08 14:00:00Z]
          }
        ],
        tracks: [
          %Track{
            name: "Loop",
            segments: [
              %Segment{
                trackpoints: [
                  point(40.0, -105.0, ~U[2026-05-08 14:00:00Z], 1600.5),
                  point(40.1, -105.25, ~U[2026-05-08 14:00:05.250Z])
                ]
              }
            ]
          }
        ]
      }

      assert render(gpx) == """
             <?xml version="1.0" encoding="UTF-8"?>
             <gpx version="1.1" creator="Revix" xmlns="http://www.topografix.com/GPX/1/1" xmlns:revix="urn:revix:gpx:1">
             <metadata><name>Walk</name></metadata>
             <wpt lat="40.0" lon="-105.0"><ele>1600.5</ele><time>2026-05-08T14:00:00Z</time><name>Start</name><type>start</type></wpt>
             <trk><name>Loop</name>
             <trkseg>
             <trkpt lat="40.0" lon="-105.0"><ele>1600.5</ele><time>2026-05-08T14:00:00Z</time></trkpt>
             <trkpt lat="40.1" lon="-105.25"><time>2026-05-08T14:00:05.250Z</time></trkpt>
             </trkseg>
             </trk>
             </gpx>
             """
    end

    test "writes a waypoint's id in a Revix extension, after its type" do
      gpx = %Gpx{
        waypoints: [%Waypoint{id: "abcDEF12345", lat: 40.0, lon: -105.0, kind: :stop}],
        tracks: []
      }

      assert render(gpx) =~
               ~s(<wpt lat="40.0" lon="-105.0"><type>stop</type><extensions><revix:id>abcDEF12345</revix:id></extensions></wpt>)
    end

    test "writes a gap's end time in a Revix extension, after its id" do
      gpx = %Gpx{
        waypoints: [
          %Waypoint{
            id: "abcDEF12345",
            lat: 40.0,
            lon: -105.0,
            kind: :gap,
            end_time: ~U[2026-05-08 14:57:36Z]
          }
        ],
        tracks: []
      }

      assert render(gpx) =~
               ~s(<type>gap</type><extensions><revix:id>abcDEF12345</revix:id><revix:end>2026-05-08T14:57:36Z</revix:end></extensions></wpt>)
    end

    test "writes an end time without an id" do
      gpx = %Gpx{
        waypoints: [
          %Waypoint{lat: 40.0, lon: -105.0, kind: :gap, end_time: ~U[2026-05-08 14:57:36Z]}
        ],
        tracks: []
      }

      assert render(gpx) =~
               ~s(<type>gap</type><extensions><revix:end>2026-05-08T14:57:36Z</revix:end></extensions></wpt>)
    end

    test "omits a missing name, elevation, and time" do
      gpx = %Gpx{
        waypoints: [%Waypoint{kind: :marked, lat: 40.0, lon: -105.0}],
        tracks: [
          %Track{
            segments: [%Segment{trackpoints: [point(40.0, -105.0, ~U[2026-05-08 14:00:00Z])]}]
          }
        ]
      }

      output = render(gpx)

      refute output =~ "<metadata>"
      assert output =~ ~s(<wpt lat="40.0" lon="-105.0"><type>marked</type></wpt>)
      assert output =~ "<trk>\n<trkseg>"
    end

    test "escapes text" do
      gpx = %Gpx{
        name: ~s(Fish & "Chips" <here>),
        waypoints: [%Waypoint{name: "Bob's <b>bar</b>", kind: :marked, lat: 40.0, lon: -105.0}],
        tracks: [
          %Track{
            name: "A&B",
            segments: [%Segment{trackpoints: [point(40.0, -105.0, ~U[2026-05-08 14:00:00Z])]}]
          }
        ]
      }

      output = render(gpx)

      assert output =~ "<name>Fish &amp; &quot;Chips&quot; &lt;here&gt;</name>"
      assert output =~ "<name>Bob&apos;s &lt;b&gt;bar&lt;/b&gt;</name>"
      assert output =~ "<trk><name>A&amp;B</name>"
      refute output =~ "<b>"
    end

    test "skips empty segments and tracks left with none" do
      gpx = %Gpx{
        tracks: [
          %Track{name: "Empty", segments: [%Segment{trackpoints: []}]},
          %Track{
            name: "Kept",
            segments: [
              %Segment{trackpoints: []},
              %Segment{trackpoints: [point(40.0, -105.0, ~U[2026-05-08 14:00:00Z])]}
            ]
          }
        ]
      }

      output = render(gpx)

      refute output =~ "Empty"
      assert length(String.split(output, "<trkseg>")) == 2
    end

    test "round-trips through the parser" do
      {:ok, gpx} = GpxParser.parse_file(Path.join(@fixtures, "walk_with_stops.gpx"))
      normalized = Processor.normalize(gpx)

      {:ok, reparsed} =
        normalized
        |> GpxWriter.stream()
        |> Stream.map(&IO.iodata_to_binary/1)
        |> GpxParser.parse()

      non_empty = fn tracks ->
        for track <- tracks,
            segment <- track.segments,
            segment.trackpoints != [],
            do: segment.trackpoints
      end

      assert non_empty.(reparsed.tracks) == non_empty.(normalized.tracks)
      assert reparsed.name == "Walk with stops"

      assert Enum.map(reparsed.waypoints, &{&1.name, &1.lat, &1.lon, &1.ele, &1.time}) ==
               Enum.map(normalized.waypoints, &{&1.name, &1.lat, &1.lon, &1.ele, &1.time})
    end
  end

  describe "write_file/2" do
    @tag :tmp_dir
    test "writes the document to disk", %{tmp_dir: tmp_dir} do
      gpx = %Gpx{
        tracks: [
          %Track{
            segments: [%Segment{trackpoints: [point(40.0, -105.0, ~U[2026-05-08 14:00:00Z])]}]
          }
        ]
      }

      path = Path.join(tmp_dir, "trace.gpx")

      assert :ok = GpxWriter.write_file(gpx, path)
      assert File.read!(path) == render(gpx)
    end
  end
end
