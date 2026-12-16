defmodule Revix.Ecto.WaypointKind do
  @moduledoc """
  How a trace waypoint came to be: `:start` and `:end` mark the trace's
  endpoints, `:stop` a detected dwell, `:gap` a stretch with no recorded
  fixes, and `:marked` a `<wpt>` from the uploaded file.
  """
  use Revix.Ecto.Enum, values: [:start, :stop, :end, :marked, :gap]
end
