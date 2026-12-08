defmodule Revix.Traces.GpxWriter do
  @moduledoc """
  Renders a `Revix.Traces.Gpx` as a GPX 1.1 document, lazily: `stream/1`
  yields iodata one element at a time, so a long trace is never built into a
  single binary. All text is XML-escaped, and no HTML is embedded. A
  waypoint's stored id goes in a `<revix:id>` extension, and a recording
  gap's end time in `<revix:end>`.

  Empty segments (a processed trace that starts stopped has one) are left
  out, as are tracks left with no segments.
  """
  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint, Waypoint}

  @revix_ns "urn:revix:gpx:1"

  def write_file(%Gpx{} = gpx, path) do
    gpx |> stream() |> Stream.into(File.stream!(path)) |> Stream.run()
  end

  def stream(%Gpx{} = gpx) do
    Stream.concat([
      [
        ~s(<?xml version="1.0" encoding="UTF-8"?>\n),
        ~s(<gpx version="1.1" creator="Revix" xmlns="http://www.topografix.com/GPX/1/1" xmlns:revix="#{@revix_ns}">\n),
        metadata(gpx.name)
      ],
      Stream.map(gpx.waypoints, &waypoint/1),
      Stream.flat_map(gpx.tracks, &track/1),
      ["</gpx>\n"]
    ])
  end

  defp metadata(nil), do: []
  defp metadata(name), do: ["<metadata>", tag("name", name), "</metadata>\n"]

  defp waypoint(%Waypoint{} = waypoint) do
    [
      position("wpt", waypoint),
      optional("ele", waypoint.ele),
      optional("time", waypoint.time),
      optional("name", waypoint.name),
      tag("type", Atom.to_string(waypoint.kind)),
      extensions(waypoint.id, waypoint.end_time),
      "</wpt>\n"
    ]
  end

  defp extensions(nil, nil), do: []

  defp extensions(id, end_time),
    do: [
      "<extensions>",
      optional("revix:id", id),
      optional("revix:end", end_time),
      "</extensions>"
    ]

  defp track(%Track{} = track) do
    track.segments
    |> Enum.reject(&match?(%Segment{trackpoints: []}, &1))
    |> track_elements(track.name)
  end

  defp track_elements([], _name), do: []

  defp track_elements(segments, name) do
    Stream.concat([
      ["<trk>", optional("name", name), "\n"],
      Stream.flat_map(segments, &segment/1),
      ["</trk>\n"]
    ])
  end

  defp segment(%Segment{trackpoints: trackpoints}) do
    Stream.concat([["<trkseg>\n"], Stream.map(trackpoints, &trackpoint/1), ["</trkseg>\n"]])
  end

  defp trackpoint(%Trackpoint{} = point) do
    [
      position("trkpt", point),
      optional("ele", point.ele),
      optional("time", point.time),
      "</trkpt>\n"
    ]
  end

  defp position(element, %{lat: lat, lon: lon}) do
    [?<, element, ~s( lat="), Float.to_string(lat), ~s(" lon="), Float.to_string(lon), ~s(">)]
  end

  defp optional(_element, nil), do: []
  defp optional(element, %DateTime{} = time), do: tag(element, DateTime.to_iso8601(time))
  defp optional(element, value) when is_float(value), do: tag(element, Float.to_string(value))
  defp optional(element, value), do: tag(element, value)

  defp tag(element, text), do: [?<, element, ?>, escape(text), "</", element, ?>]

  defp escape(text) do
    for <<char <- text>>, into: "" do
      case char do
        ?& -> "&amp;"
        ?< -> "&lt;"
        ?> -> "&gt;"
        ?" -> "&quot;"
        ?' -> "&apos;"
        _ -> <<char>>
      end
    end
  end
end
