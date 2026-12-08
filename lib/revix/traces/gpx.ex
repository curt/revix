defmodule Revix.Traces.Gpx do
  @moduledoc """
  In-memory GPX document. Traces are never persisted point by point: these
  structs exist only while a GPX file is parsed, normalized, and written back.
  """
  defstruct name: nil, tracks: [], waypoints: []

  defmodule Track do
    @moduledoc false
    defstruct name: nil, segments: []
  end

  defmodule Segment do
    @moduledoc false
    defstruct trackpoints: []
  end

  defmodule Trackpoint do
    @moduledoc false
    defstruct lat: nil, lon: nil, ele: nil, time: nil
  end

  defmodule Waypoint do
    @moduledoc """
    A named point on a trace. `kind` is `:marked` for a `<wpt>` from the
    uploaded file, `:stop` for a detected dwell, `:gap` for a stretch with no
    fixes, and `:start` / `:end` for the trace's endpoints. A gap sits at the
    last fix before it, timed there, with `end_time` the time recording
    resumed. `id` is the stored waypoint's id, once it has one; the writer
    puts it and any `end_time` in the file, so the map can match the point to
    its row.
    """
    defstruct id: nil,
              name: nil,
              lat: nil,
              lon: nil,
              ele: nil,
              time: nil,
              end_time: nil,
              kind: :marked
  end
end
