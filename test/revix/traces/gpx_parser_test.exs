defmodule Revix.Traces.GpxParserTest do
  use ExUnit.Case, async: true

  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint, Waypoint}
  alias Revix.Traces.GpxParser

  defp gpx(body) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n),
      ~s(<gpx version="1.1" creator="test" xmlns="http://www.topografix.com/GPX/1/1">),
      body,
      "</gpx>"
    ]
  end

  defp trkpt(lat, lon, time, ele \\ nil) do
    ele_tag = if ele, do: "<ele>#{ele}</ele>", else: ""
    time_tag = if time, do: "<time>#{time}</time>", else: ""
    ~s(<trkpt lat="#{lat}" lon="#{lon}">#{ele_tag}#{time_tag}</trkpt>)
  end

  defp one_track(points), do: "<trk><trkseg>#{Enum.join(points)}</trkseg></trk>"

  describe "parse/1" do
    test "reads the metadata name" do
      doc =
        gpx(
          "<metadata><name>Morning walk</name></metadata>" <>
            one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])
        )

      assert {:ok, %Gpx{name: "Morning walk"}} = GpxParser.parse(doc)
    end

    test "leaves the name nil without metadata" do
      doc = gpx(one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")]))

      assert {:ok, %Gpx{name: nil}} = GpxParser.parse(doc)
    end

    test "reads tracks, segments, and trackpoints in document order" do
      doc =
        gpx("""
        <trk><name>First</name>
          <trkseg>#{trkpt(40.0, -105.0, "2026-01-01T12:00:00Z", 1600.5)}#{trkpt(40.1, -105.1, "2026-01-01T12:00:10Z")}</trkseg>
          <trkseg>#{trkpt(40.2, -105.2, "2026-01-01T12:01:00Z")}</trkseg>
        </trk>
        <trk><name>Second</name><trkseg>#{trkpt(41.0, -106.0, "2026-01-01T13:00:00Z")}</trkseg></trk>
        """)

      assert {:ok, %Gpx{tracks: [first, second]}} = GpxParser.parse(doc)

      assert %Track{
               name: "First",
               segments: [
                 %Segment{
                   trackpoints: [
                     %Trackpoint{
                       lat: 40.0,
                       lon: -105.0,
                       ele: 1600.5,
                       time: ~U[2026-01-01 12:00:00Z]
                     },
                     %Trackpoint{lat: 40.1, lon: -105.1, ele: nil, time: ~U[2026-01-01 12:00:10Z]}
                   ]
                 },
                 %Segment{trackpoints: [%Trackpoint{lat: 40.2, lon: -105.2}]}
               ]
             } = first

      assert %Track{name: "Second", segments: [%Segment{trackpoints: [%Trackpoint{lat: 41.0}]}]} =
               second
    end

    test "reads waypoints as marked, with optional time and elevation" do
      doc =
        gpx("""
        <wpt lat="40.5" lon="-105.5"><ele>1700</ele><time>2026-01-01T12:30:00Z</time><name>Trailhead</name></wpt>
        <wpt lat="40.6" lon="-105.6"><name>Bench</name></wpt>
        #{one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])}
        """)

      assert {:ok, %Gpx{waypoints: waypoints}} = GpxParser.parse(doc)

      assert [
               %Waypoint{
                 name: "Trailhead",
                 lat: 40.5,
                 lon: -105.5,
                 ele: 1700.0,
                 time: ~U[2026-01-01 12:30:00Z],
                 kind: :marked
               },
               %Waypoint{
                 name: "Bench",
                 lat: 40.6,
                 lon: -105.6,
                 ele: nil,
                 time: nil,
                 kind: :marked
               }
             ] = waypoints
    end

    test "shifts offset times to UTC" do
      doc = gpx(one_track([trkpt(40.0, -105.0, "2026-01-01T05:00:00-07:00")]))

      assert {:ok, %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: [point]}]}]}} =
               GpxParser.parse(doc)

      assert point.time == ~U[2026-01-01 12:00:00Z]
      assert point.time.time_zone == "Etc/UTC"
    end

    test "keeps fractional seconds" do
      doc = gpx(one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00.250Z")]))

      assert {:ok, %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: [point]}]}]}} =
               GpxParser.parse(doc)

      assert point.time == ~U[2026-01-01 12:00:00.250Z]
    end

    test "drops trackpoints without a usable time or position" do
      doc =
        gpx(
          one_track([
            trkpt(40.0, -105.0, nil),
            trkpt(40.1, -105.1, "yesterday"),
            trkpt("north", -105.2, "2026-01-01T12:00:00Z"),
            trkpt(40.3, -105.3, "2026-01-01T12:00:05Z")
          ])
        )

      assert {:ok, %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: [point]}]}]}} =
               GpxParser.parse(doc)

      assert point.lat == 40.3
    end

    test "drops segments and tracks left without trackpoints" do
      doc =
        gpx("""
        <trk><name>Empty</name><trkseg>#{trkpt(40.0, -105.0, nil)}</trkseg></trk>
        <trk><name>Kept</name>
          <trkseg></trkseg>
          <trkseg>#{trkpt(40.1, -105.1, "2026-01-01T12:00:00Z")}</trkseg>
        </trk>
        """)

      assert {:ok, %Gpx{tracks: [%Track{name: "Kept", segments: [%Segment{}]}]}} =
               GpxParser.parse(doc)
    end

    test "drops waypoints without a position" do
      doc =
        gpx(
          ~s(<wpt lat="x" lon="-105.5"><name>Nowhere</name></wpt>) <>
            one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])
        )

      assert {:ok, %Gpx{waypoints: []}} = GpxParser.parse(doc)
    end

    test "treats a blank name as nil" do
      doc =
        gpx(
          ~s(<wpt lat="40.5" lon="-105.5"><name>  </name></wpt>) <>
            "<trk><name></name><trkseg>#{trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")}</trkseg></trk>"
        )

      assert {:ok, %Gpx{waypoints: [%Waypoint{name: nil}], tracks: [%Track{name: nil}]}} =
               GpxParser.parse(doc)
    end

    test "refuses a document with no timed trackpoints" do
      doc = gpx(one_track([trkpt(40.0, -105.0, nil)]))

      assert {:error, :no_timed_trackpoints} = GpxParser.parse(doc)
    end

    test "refuses a document with no tracks" do
      doc = gpx(~s(<wpt lat="40.5" lon="-105.5"><name>Only</name></wpt>))

      assert {:error, :no_timed_trackpoints} = GpxParser.parse(doc)
    end

    test "reads a document with no tracks when that is allowed" do
      doc = gpx(~s(<wpt lat="40.5" lon="-105.5"><name>Only</name></wpt>))

      assert {:ok, %Gpx{tracks: [], waypoints: [%Waypoint{name: "Only"}]}} =
               GpxParser.parse(doc, allow_no_tracks: true)
    end

    test "still refuses a document that is not GPX when no tracks are allowed" do
      assert {:error, :invalid_gpx} = GpxParser.parse(["<kml></kml>"], allow_no_tracks: true)
    end

    @tag timeout: 5_000
    test "refuses an empty document" do
      assert {:error, :invalid_gpx} = GpxParser.parse("")
      assert {:error, :invalid_gpx} = GpxParser.parse([""])
      assert {:error, :invalid_gpx} = GpxParser.parse([])
    end

    test "accepts a leading byte-order mark" do
      doc = ["\uFEFF", gpx(one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")]))]

      assert {:ok, %Gpx{tracks: [%Track{}]}} = GpxParser.parse(doc)
    end

    test "converts text to UTF-8 from the declared encoding" do
      doc = [
        ~s(<?xml version="1.0" encoding="ISO-8859-1"?><gpx><metadata><name>Caf),
        0xE9,
        "</name></metadata>",
        one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")]),
        "</gpx>"
      ]

      assert {:ok, %Gpx{name: "Café"}} = GpxParser.parse(doc)
    end

    test "joins text split by entities, CDATA, and comments" do
      doc =
        gpx([
          "<metadata><name>Fish &amp; <![CDATA[<chips>]]><!-- salt --> &#233;</name></metadata>",
          one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])
        ])

      assert {:ok, %Gpx{name: "Fish & <chips> é"}} = GpxParser.parse(doc)
    end

    test "ignores the names, times, and points of other elements" do
      doc =
        gpx("""
        <metadata><author><name>Ada</name></author><time>2020-01-01T00:00:00Z</time></metadata>
        <wpt lat="40.5" lon="-105.5"><extensions><x:name>Extra</x:name><name>Inner</name></extensions></wpt>
        <rte><name>Route</name><rtept lat="1" lon="2"><time>2020-01-01T00:00:00Z</time></rtept></rte>
        <trk><link><name>Link</name></link><name>Loop</name><trkseg>
          <trkpt lat="40.0" lon="-105.0"><time>2026-01-01T12:00:00Z</time><name>Point</name>
            <extensions><ele>9</ele><x:ele>8</x:ele></extensions></trkpt>
        </trkseg></trk>
        """)

      assert {:ok,
              %Gpx{
                name: nil,
                waypoints: [%Waypoint{name: nil}],
                tracks: [
                  %Track{
                    name: "Loop",
                    segments: [%Segment{trackpoints: [%Trackpoint{lat: 40.0, ele: nil}]}]
                  }
                ]
              }} = GpxParser.parse(doc)
    end

    test "leaves out elements nested in a value" do
      doc =
        gpx([
          "<metadata><name>Morning <b>very</b> walk</name></metadata>",
          one_track([trkpt(40.0, -105.0, "2026-01-01T<x/>12:00:00Z")])
        ])

      assert {:ok, %Gpx{name: "Morning  walk", tracks: [%Track{segments: [segment]}]}} =
               GpxParser.parse(doc)

      assert [%Trackpoint{time: ~U[2026-01-01 12:00:00Z]}] = segment.trackpoints
    end

    test "ignores prefixed elements and attributes" do
      doc =
        gpx([
          ~s(<wpt lat="40.5" lon="-105.5" x:lat="1"><x:name>Extra</x:name><x:ele>9</x:ele></wpt>),
          one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])
        ])

      assert {:ok, %Gpx{waypoints: [waypoint]}} = GpxParser.parse(doc)
      assert waypoint == %Waypoint{lat: 40.5, lon: -105.5, kind: :marked}
    end

    test "does not carry a track's name or points over to the next" do
      doc =
        gpx("""
        <trk><name>First</name><trkseg>#{trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")}</trkseg></trk>
        <trk><trkseg>#{trkpt(41.0, -105.0, "2026-01-01T13:00:00Z")}</trkseg></trk>
        """)

      assert {:ok, %Gpx{tracks: [%Track{name: "First"}, second]}} = GpxParser.parse(doc)

      assert %Track{name: nil, segments: [%Segment{trackpoints: [%Trackpoint{lat: 41.0}]}]} =
               second
    end

    test "does not carry a point's values over to the next" do
      doc =
        gpx([
          ~s(<wpt lat="40.5" lon="-105.5"><ele>5</ele><name>First</name></wpt>),
          ~s(<wpt lat="40.6" lon="-105.6"></wpt>),
          one_track([
            trkpt(40.0, -105.0, "2026-01-01T12:00:00Z", 1600),
            trkpt(40.1, -105.1, "2026-01-01T12:00:05Z")
          ])
        ])

      assert {:ok, %Gpx{waypoints: [_, second], tracks: [%Track{segments: [segment]}]}} =
               GpxParser.parse(doc)

      assert second == %Waypoint{lat: 40.6, lon: -105.6, kind: :marked}
      assert Enum.map(segment.trackpoints, & &1.ele) == [1600.0, nil]
    end

    test "never makes atoms from element or attribute names" do
      id = System.unique_integer([:positive])

      doc =
        gpx([
          ~s(<extensions><element#{id} attribute#{id}="1"/></extensions>),
          one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])
        ])

      assert {:ok, %Gpx{}} = GpxParser.parse(doc)
      assert_raise ArgumentError, fn -> String.to_existing_atom("element#{id}") end
      assert_raise ArgumentError, fn -> String.to_existing_atom("attribute#{id}") end
    end

    test "never holds a long track as XML" do
      points = for i <- 1..10_000, do: trkpt(40.0 + i / 100_000, -105.0, "2026-01-01T12:00:00Z")
      doc = IO.iodata_to_binary(gpx(one_track(points)))

      {pid, ref} =
        spawn_monitor(fn ->
          # 48 MB; as an XML tree these points take over 200 MB.
          Process.flag(:max_heap_size, %{size: 6_000_000, kill: true, error_logger: false})
          {:ok, %Gpx{}} = GpxParser.parse(doc)
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 10_000
    end

    test "refuses malformed XML" do
      assert {:error, :invalid_gpx} = GpxParser.parse(["<gpx><trk><trkseg>"])
    end

    test "refuses a document whose root is not gpx" do
      assert {:error, :invalid_gpx} =
               GpxParser.parse([~s(<?xml version="1.0"?><kml><trk></trk></kml>)])
    end

    test "refuses DTD entities instead of expanding them" do
      doc = [
        ~s(<?xml version="1.0"?>),
        ~s(<!DOCTYPE gpx [<!ENTITY boom "boom">]>),
        ~s(<gpx version="1.1"><metadata><name>&boom;</name></metadata>),
        one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")]),
        "</gpx>"
      ]

      assert {:error, :invalid_gpx} = GpxParser.parse(doc)
    end

    test "refuses a reference to an external DTD" do
      doc = [
        ~s(<?xml version="1.0"?>),
        ~s(<!DOCTYPE gpx SYSTEM "http://example.invalid/gpx.dtd">),
        ~s(<gpx version="1.1">),
        one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")]),
        "</gpx>"
      ]

      assert {:error, :invalid_gpx} = GpxParser.parse(doc)
    end

    test "tolerates whitespace around values" do
      doc =
        gpx("""
        <trk><trkseg>
          <trkpt lat=" 40.0 " lon=" -105.0 ">
            <ele>
              1600.5
            </ele>
            <time>
              2026-01-01T12:00:00Z
            </time>
          </trkpt>
        </trkseg></trk>
        """)

      assert {:ok, %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: [point]}]}]}} =
               GpxParser.parse(doc)

      assert %Trackpoint{lat: 40.0, lon: -105.0, ele: 1600.5, time: ~U[2026-01-01 12:00:00Z]} =
               point
    end

    test "drops trackpoints whose coordinates only start with a number" do
      doc =
        gpx(
          one_track([
            trkpt("40.1deg", -105.1, "2026-01-01T12:00:00Z"),
            trkpt(40.2, -105.2, "2026-01-01T12:00:05Z")
          ])
        )

      assert {:ok, %Gpx{tracks: [%Track{segments: [%Segment{trackpoints: [point]}]}]}} =
               GpxParser.parse(doc)

      assert point.lat == 40.2
    end
  end

  describe "parse_file/1" do
    test "reads a file longer than one read, whose text spans two" do
      path = Path.join(Revix.TmpDir.tmp_dir!(), "long.gpx")
      name = String.duplicate("é", 100_000)

      File.write!(
        path,
        gpx([
          "<metadata><name>",
          name,
          "</name></metadata>",
          one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])
        ])
      )

      assert {:ok, %Gpx{name: ^name}} = GpxParser.parse_file(path)
    end

    test "refuses an empty file" do
      path = Path.join(Revix.TmpDir.tmp_dir!(), "empty.gpx")
      File.write!(path, "")

      assert {:error, :invalid_gpx} = GpxParser.parse_file(path)
    end

    test "parses a GPX file from disk" do
      path = Path.join(Revix.TmpDir.tmp_dir!(), "walk.gpx")
      File.write!(path, gpx(one_track([trkpt(40.0, -105.0, "2026-01-01T12:00:00Z")])))

      assert {:ok, %Gpx{tracks: [%Track{}]}} = GpxParser.parse_file(path)
    end
  end
end
