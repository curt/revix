defmodule Revix.Traces.GpxParser do
  @moduledoc """
  Streams a GPX 1.x document into `Revix.Traces.Gpx` structs.

  The document is pulled through `SweetXml.stream_tags!/3`, so only one
  `<trk>` or `<wpt>` tree is held as XML at a time; each is discarded from the
  root once read. DTDs are refused outright (`dtd: :none`), which blocks
  external-entity and entity-expansion attacks on uploaded files.

  Trackpoints without a parseable time or position are dropped, as are the
  segments and tracks they leave empty. Times are normalized to UTC.
  """
  import SweetXml, only: [sigil_x: 2, xpath: 2, xpath: 3]

  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint, Waypoint}

  @streamed [:metadata, :wpt, :trk]

  def parse_file(path), do: path |> File.stream!(64 * 1024) |> parse()

  @doc """
  Parses a GPX document. One without a timed trackpoint is refused, unless
  `:allow_no_tracks` is true: a normalized trace that is all one stop has none.
  """
  def parse(doc, opts \\ []) do
    doc
    |> SweetXml.stream_tags!([:gpx | @streamed], discard: @streamed, dtd: :none, quiet: true)
    |> Enum.reduce({:no_root, %Gpx{}}, &collect/2)
    |> finish(Keyword.get(opts, :allow_no_tracks, false))
  rescue
    _ in [SweetXml.XmerlFatal, SweetXml.DTDError] -> {:error, :invalid_gpx}
  end

  defp collect({:metadata, el}, {root, gpx}) do
    {root, %{gpx | name: blank_to_nil(xpath(el, ~x"./name/text()"s))}}
  end

  defp collect({:wpt, el}, {root, gpx}) do
    {root, %{gpx | waypoints: prepend(waypoint(el), gpx.waypoints)}}
  end

  defp collect({:trk, el}, {root, gpx}) do
    {root, %{gpx | tracks: prepend(track(el), gpx.tracks)}}
  end

  defp collect({:gpx, _el}, {_root, gpx}), do: {:root, gpx}

  defp finish({:no_root, _gpx}, _allow_no_tracks), do: {:error, :invalid_gpx}
  defp finish({:root, %Gpx{tracks: []}}, false), do: {:error, :no_timed_trackpoints}

  defp finish({:root, gpx}, _allow_no_tracks) do
    {:ok, %{gpx | tracks: Enum.reverse(gpx.tracks), waypoints: Enum.reverse(gpx.waypoints)}}
  end

  defp prepend(nil, list), do: list
  defp prepend(item, list), do: [item | list]

  defp waypoint(el) do
    el
    |> xpath(~x".",
      name: ~x"./name/text()"s,
      lat: ~x"./@lat"s,
      lon: ~x"./@lon"s,
      ele: ~x"./ele/text()"s,
      time: ~x"./time/text()"s
    )
    |> build_waypoint()
  end

  defp build_waypoint(raw) do
    with {:ok, lat} <- parse_float(raw.lat),
         {:ok, lon} <- parse_float(raw.lon) do
      %Waypoint{
        name: blank_to_nil(raw.name),
        lat: lat,
        lon: lon,
        ele: optional(parse_float(raw.ele)),
        time: optional(parse_time(raw.time)),
        kind: :marked
      }
    else
      :error -> nil
    end
  end

  defp track(el) do
    raw =
      xpath(el, ~x".",
        name: ~x"./name/text()"s,
        segments: [
          ~x"./trkseg"l,
          trackpoints: [
            ~x"./trkpt"l,
            lat: ~x"./@lat"s,
            lon: ~x"./@lon"s,
            ele: ~x"./ele/text()"s,
            time: ~x"./time/text()"s
          ]
        ]
      )

    raw.segments
    |> Enum.map(&segment/1)
    |> Enum.reject(&is_nil/1)
    |> build_track(blank_to_nil(raw.name))
  end

  defp build_track([], _name), do: nil
  defp build_track(segments, name), do: %Track{name: name, segments: segments}

  defp segment(raw) do
    raw.trackpoints
    |> Enum.map(&trackpoint/1)
    |> Enum.reject(&is_nil/1)
    |> build_segment()
  end

  defp build_segment([]), do: nil
  defp build_segment(trackpoints), do: %Segment{trackpoints: trackpoints}

  defp trackpoint(raw) do
    with {:ok, lat} <- parse_float(raw.lat),
         {:ok, lon} <- parse_float(raw.lon),
         {:ok, time} <- parse_time(raw.time) do
      %Trackpoint{lat: lat, lon: lon, ele: optional(parse_float(raw.ele)), time: time}
    else
      :error -> nil
    end
  end

  defp parse_float(text) do
    case text |> String.trim() |> Float.parse() do
      {value, ""} -> {:ok, value}
      _ -> :error
    end
  end

  defp parse_time(text) do
    case text |> String.trim() |> DateTime.from_iso8601() do
      {:ok, datetime, _offset} -> {:ok, datetime}
      {:error, _} -> :error
    end
  end

  defp optional({:ok, value}), do: value
  defp optional(:error), do: nil

  defp blank_to_nil(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
