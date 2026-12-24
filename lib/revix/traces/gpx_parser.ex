defmodule Revix.Traces.GpxParser do
  @moduledoc """
  Reads a GPX 1.x document into `Revix.Traces.Gpx` structs.

  The document goes through OTP's SAX parser, so it is never held as an XML
  tree, and its element names never become atoms. DTDs are refused outright,
  which blocks external-entity and entity-expansion attacks on uploaded files.

  Trackpoints without a parseable time or position are dropped, as are the
  segments and tracks they leave empty. Times are normalized to UTC.
  """
  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint, Waypoint}

  @read_bytes 64 * 1024

  # Element paths, innermost first.
  @gpx [~c"gpx"]
  @metadata [~c"metadata" | @gpx]
  @wpt [~c"wpt" | @gpx]
  @trk [~c"trk" | @gpx]
  @trkseg [~c"trkseg" | @trk]
  @trkpt [~c"trkpt" | @trkseg]

  @metadata_name [~c"name" | @metadata]
  @trk_name [~c"name" | @trk]

  # What is kept of a point, and where it is found.
  @point_fields %{
    [~c"name" | @wpt] => :name,
    [~c"ele" | @wpt] => :ele,
    [~c"time" | @wpt] => :time,
    [~c"ele" | @trkpt] => :ele,
    [~c"time" | @trkpt] => :time
  }

  @text_paths [@metadata_name, @trk_name | Map.keys(@point_fields)]

  # `path` is where the parser is. `texts` has an entry for each element in it:
  # the text read so far, newest first, or nil where none is wanted. The rest
  # is the track, segment, and point being read, lists newest first.
  defstruct path: [],
            texts: [],
            root?: false,
            gpx: %Gpx{},
            track_name: nil,
            segments: [],
            trackpoints: [],
            point: %{}

  @doc "Parses a GPX file, reading it in chunks. See `parse/2`."
  def parse_file(path) do
    File.open!(path, [:read, :binary], fn file ->
      read = fn _state -> {read_chunk(IO.binread(file, @read_bytes)), nil} end
      {first, _state} = read.(nil)
      parse_stream(first, read, false)
    end)
  end

  defp read_chunk(:eof), do: ""
  defp read_chunk(chunk) when is_binary(chunk), do: chunk

  @doc """
  Parses a GPX document: a binary, or an enumerable of iodata. One without a
  timed trackpoint is refused, unless `:allow_no_tracks` is true: a normalized
  trace that is all one stop has none.
  """
  def parse(doc, opts \\ []) do
    doc
    |> to_binary()
    |> parse_stream(&{"", &1}, Keyword.get(opts, :allow_no_tracks, false))
  end

  defp to_binary(doc) when is_binary(doc), do: doc
  defp to_binary(doc), do: doc |> Enum.to_list() |> IO.iodata_to_binary()

  # `read` returns the next chunk, or "" at the end.
  defp parse_stream(first, read, allow_no_tracks) do
    first
    |> :xmerl_sax_parser.stream(
      continuation_fun: read,
      continuation_state: nil,
      event_fun: &handle_event/3,
      event_state: %__MODULE__{}
    )
    |> finish(allow_no_tracks)
  end

  defp finish({:ok, %{root?: false}, _rest}, _allow_no_tracks), do: {:error, :invalid_gpx}

  defp finish({:ok, %{gpx: %Gpx{tracks: []}}, _rest}, false),
    do: {:error, :no_timed_trackpoints}

  defp finish({:ok, %{gpx: gpx}, _rest}, _allow_no_tracks) do
    {:ok, %{gpx | tracks: Enum.reverse(gpx.tracks), waypoints: Enum.reverse(gpx.waypoints)}}
  end

  defp finish(_error, _allow_no_tracks), do: {:error, :invalid_gpx}

  ## Events

  defp handle_event({:startElement, _uri, _local, name, attributes}, _location, state) do
    path = [element(name) | state.path]
    open(path, attributes, %{state | path: path, texts: [wanted_text(path) | state.texts]})
  end

  defp handle_event({:endElement, _uri, _local, _name}, _location, %{path: path} = state) do
    [text | texts] = state.texts
    close(path, text, %{state | path: tl(path), texts: texts})
  end

  defp handle_event({:characters, more}, _location, %{texts: [text | texts]} = state)
       when is_list(text),
       do: %{state | texts: [[more | text] | texts]}

  # A throw stops the parser, before it reads the DTD's contents.
  defp handle_event({:startDTD, _name, _public, _system}, _location, _state),
    do: throw({:error, :dtd})

  defp handle_event(_event, _location, state), do: state

  # GPX elements are matched by their unprefixed names.
  defp element({[], name}), do: name
  defp element({_prefix, _name}), do: :prefixed

  defp wanted_text(path) when path in @text_paths, do: []
  defp wanted_text(_path), do: nil

  defp open(@gpx, _attributes, state), do: %{state | root?: true}
  defp open(@trk, _attributes, state), do: %{state | track_name: nil, segments: []}
  defp open(@trkseg, _attributes, state), do: %{state | trackpoints: []}
  defp open(@trkpt, attributes, state), do: %{state | point: position(attributes)}
  defp open(@wpt, attributes, state), do: %{state | point: position(attributes)}
  defp open(_path, _attributes, state), do: state

  defp position(attributes) do
    for {_uri, [], name, value} <- attributes, name in [~c"lat", ~c"lon"], into: %{} do
      {position_field(name), List.to_string(value)}
    end
  end

  defp position_field(~c"lat"), do: :lat
  defp position_field(~c"lon"), do: :lon

  defp close(@metadata_name, text, state), do: put_in(state.gpx.name, name(text))
  defp close(@trk_name, text, state), do: %{state | track_name: name(text)}

  defp close(@trkpt, _text, state),
    do: %{state | trackpoints: prepend(trackpoint(state.point), state.trackpoints)}

  defp close(@trkseg, _text, state),
    do: %{state | segments: prepend(segment(state.trackpoints), state.segments)}

  defp close(@trk, _text, state),
    do: update_in(state.gpx.tracks, &prepend(track(state.segments, state.track_name), &1))

  defp close(@wpt, _text, state),
    do: update_in(state.gpx.waypoints, &prepend(waypoint(state.point), &1))

  defp close(path, text, state) when is_map_key(@point_fields, path),
    do: put_in(state.point[@point_fields[path]], join(text))

  defp close(_path, _text, state), do: state

  ## Building

  defp prepend(nil, list), do: list
  defp prepend(item, list), do: [item | list]

  defp track([], _name), do: nil
  defp track(segments, name), do: %Track{name: name, segments: Enum.reverse(segments)}

  defp segment([]), do: nil
  defp segment(trackpoints), do: %Segment{trackpoints: Enum.reverse(trackpoints)}

  defp trackpoint(raw) do
    with {:ok, lat} <- parse_float(raw[:lat]),
         {:ok, lon} <- parse_float(raw[:lon]),
         {:ok, time} <- parse_time(raw[:time]) do
      %Trackpoint{lat: lat, lon: lon, ele: optional(parse_float(raw[:ele])), time: time}
    else
      :error -> nil
    end
  end

  defp waypoint(raw) do
    with {:ok, lat} <- parse_float(raw[:lat]),
         {:ok, lon} <- parse_float(raw[:lon]) do
      %Waypoint{
        name: blank_to_nil(raw[:name]),
        lat: lat,
        lon: lon,
        ele: optional(parse_float(raw[:ele])),
        time: optional(parse_time(raw[:time])),
        kind: :marked
      }
    else
      :error -> nil
    end
  end

  # The parser gives characters as code points, whatever the file's encoding.
  defp join(text), do: text |> Enum.reverse() |> List.to_string()

  defp name(text), do: text |> join() |> blank_to_nil()

  defp parse_float(nil), do: :error

  defp parse_float(text) do
    case text |> String.trim() |> Float.parse() do
      {value, ""} -> {:ok, value}
      _ -> :error
    end
  end

  defp parse_time(nil), do: :error

  defp parse_time(text) do
    case text |> String.trim() |> DateTime.from_iso8601() do
      {:ok, datetime, _offset} -> {:ok, datetime}
      {:error, _} -> :error
    end
  end

  defp optional({:ok, value}), do: value
  defp optional(:error), do: nil

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
