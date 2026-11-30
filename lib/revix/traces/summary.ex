defmodule Revix.Traces.Summary do
  @moduledoc """
  What a trace row stores about its normalized GPX: the earliest and latest
  trackpoint times and the distance travelled along each segment, gathered
  in one pass. Gaps between segments are not counted as distance.
  """
  alias Revix.Traces.Gpx

  defstruct starts_at: nil, ends_at: nil, distance_meters: 0.0

  def summarize(%Gpx{tracks: tracks}) do
    tracks
    |> Stream.flat_map(& &1.segments)
    |> Enum.reduce(%__MODULE__{}, &add_segment/2)
  end

  defp add_segment(segment, summary) do
    {summary, _last} = Enum.reduce(segment.trackpoints, {summary, nil}, &add_point/2)
    summary
  end

  defp add_point(point, {summary, previous}) do
    {%{
       summary
       | starts_at: earliest(summary.starts_at, point.time),
         ends_at: latest(summary.ends_at, point.time),
         distance_meters: summary.distance_meters + leg(previous, point)
     }, point}
  end

  defp leg(nil, _point), do: 0.0

  defp leg(previous, point),
    do: Haversine.distance({previous.lon, previous.lat}, {point.lon, point.lat})

  defp earliest(nil, time), do: time
  defp earliest(current, time), do: Enum.min([current, time], DateTime)

  defp latest(nil, time), do: time
  defp latest(current, time), do: Enum.max([current, time], DateTime)
end
