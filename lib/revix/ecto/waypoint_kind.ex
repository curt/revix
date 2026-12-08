defmodule Revix.Ecto.WaypointKind do
  @moduledoc """
  How a trace waypoint came to be: `:start` and `:end` mark the trace's
  endpoints, `:stop` a detected dwell, `:gap` a stretch with no recorded
  fixes, and `:marked` a `<wpt>` from the uploaded file.
  """
  use Ecto.Type

  def type, do: :string

  def cast(:start), do: {:ok, :start}
  def cast(:stop), do: {:ok, :stop}
  def cast(:end), do: {:ok, :end}
  def cast(:marked), do: {:ok, :marked}
  def cast(:gap), do: {:ok, :gap}
  def cast(_), do: :error

  def load("start"), do: {:ok, :start}
  def load("stop"), do: {:ok, :stop}
  def load("end"), do: {:ok, :end}
  def load("marked"), do: {:ok, :marked}
  def load("gap"), do: {:ok, :gap}
  def load(_), do: :error

  def dump(:start), do: {:ok, "start"}
  def dump(:stop), do: {:ok, "stop"}
  def dump(:end), do: {:ok, "end"}
  def dump(:marked), do: {:ok, "marked"}
  def dump(:gap), do: {:ok, "gap"}
  def dump(_), do: :error

  def values, do: [:start, :stop, :end, :marked, :gap]
end
