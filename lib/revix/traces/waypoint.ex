defmodule Revix.Traces.Waypoint do
  @moduledoc """
  A named point on a trace: its start, end, a detected stop, a recording gap,
  or a waypoint marked in the uploaded file. A gap is timed at its last fix
  before it, and `end_time_utc` holds when recording resumed. A waypoint may
  be linked to a place by URI.
  """
  use Revix.Schema
  import Ecto.Changeset

  schema "waypoints" do
    field :kind, Revix.Ecto.WaypointKind
    field :name, :string
    field :coordinates, Geo.PostGIS.Geometry
    field :ele, :float
    field :time_utc, :utc_datetime
    field :end_time_utc, :utc_datetime
    field :position, :integer, default: 0
    field :place_uri, :string

    belongs_to :trace, Revix.Traces.Trace
    has_one :place, Revix.Places.Place, foreign_key: :uri, references: :place_uri

    timestamps()
  end

  @doc "Renames the waypoint. A blank name clears it, leaving its kind to label it."
  def name_changeset(waypoint, attrs) do
    waypoint
    |> cast(attrs, [:name], empty_values: [nil])
    |> update_change(:name, &blank_to_nil/1)
    |> validate_length(:name, max: 200)
  end

  defp blank_to_nil(name) do
    case String.trim(name) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  @doc "The waypoint's `{lat, lon}`."
  def lat_lon(%__MODULE__{coordinates: %Geo.Point{coordinates: {lon, lat}}}), do: {lat, lon}
end
