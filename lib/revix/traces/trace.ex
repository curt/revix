defmodule Revix.Traces.Trace do
  @moduledoc """
  A recorded GPS trace. Its positions are never stored in the database: the
  normalized GPX (`file`) and the original upload (`raw_file`) live in media
  storage. The row keeps what other records relate to: its author, times,
  distance, and waypoints.
  """
  use Revix.Schema
  use Waffle.Ecto.Schema
  import Ecto.Changeset

  schema "traces" do
    field :author_uri, :string
    field :name, :string
    field :original_filename, :string
    field :raw_file, Revix.Uploaders.Gpx.Type
    field :file, Revix.Uploaders.Gpx.Type
    field :distance_meters, :float, default: 0.0

    field :starts_at_utc, :utc_datetime
    field :starts_at_local, :naive_datetime
    field :starts_tz, :string
    field :ends_at_utc, :utc_datetime
    field :ends_at_local, :naive_datetime
    field :ends_tz, :string

    has_one :author, Revix.People.Person, foreign_key: :uri, references: :author_uri
    has_many :waypoints, Revix.Traces.Waypoint, preload_order: [asc: :position]
    has_many :entry_traces, Revix.Traces.EntryTrace
    many_to_many :tags, Revix.Tags.Tag, join_through: Revix.Tags.TraceTag

    timestamps()
  end

  @summary_fields [
    :author_uri,
    :name,
    :original_filename,
    :distance_meters,
    :starts_at_utc,
    :starts_at_local,
    :starts_tz,
    :ends_at_utc,
    :ends_at_local,
    :ends_tz
  ]

  def create_changeset(trace, attrs) do
    trace
    |> cast(attrs, @summary_fields)
    |> validate_required(@summary_fields -- [:original_filename])
    |> validate_name()
    |> validate_timezone(:starts_tz)
    |> validate_timezone(:ends_tz)
  end

  @doc "Stores the GPX files. Run after `create_changeset/2` is valid."
  def attachments_changeset(changeset, attrs) do
    changeset
    |> cast_attachments(attrs, [:raw_file, :file])
    |> validate_required([:raw_file, :file])
  end

  @doc """
  Marks the normalized GPX as replaced, so its URL changes and caches fetch
  the new file. The file itself is stored separately.
  """
  def touch_file_changeset(%__MODULE__{file: file} = trace) do
    change(trace, file: %{file | updated_at: NaiveDateTime.utc_now(:second)})
  end

  @doc """
  Takes a fresh `Revix.Traces.Summary` of the normalized GPX: its distance
  and its UTC times, with local times in the zones the trace already has.
  """
  def reprocess_changeset(trace, %{distance_meters: distance, starts_at: starts, ends_at: ends}) do
    starts = DateTime.truncate(starts, :second)
    ends = DateTime.truncate(ends, :second)

    change(trace,
      distance_meters: distance,
      starts_at_utc: starts,
      starts_at_local: local(starts, trace.starts_tz),
      ends_at_utc: ends,
      ends_at_local: local(ends, trace.ends_tz)
    )
  end

  @doc """
  Renames the trace or moves it to another time zone (`starts_tz`). A new
  zone keeps the UTC times and recomputes the local ones, for both ends.
  """
  def update_changeset(trace, attrs) do
    trace
    |> cast(attrs, [:name, :starts_tz])
    |> validate_required([:name, :starts_tz])
    |> validate_name()
    |> validate_timezone(:starts_tz)
    |> rezone()
  end

  defp rezone(%Ecto.Changeset{valid?: true, changes: %{starts_tz: tz}} = changeset) do
    changeset
    |> put_change(:ends_tz, tz)
    |> put_change(:starts_at_local, local(get_field(changeset, :starts_at_utc), tz))
    |> put_change(:ends_at_local, local(get_field(changeset, :ends_at_utc), tz))
  end

  defp rezone(changeset), do: changeset

  defp local(utc, tz), do: utc |> DateTime.shift_zone!(tz) |> DateTime.to_naive()

  defp validate_name(changeset), do: validate_length(changeset, :name, max: 200)

  defp validate_timezone(changeset, field) do
    validate_change(changeset, field, fn _, tz ->
      if tz in Tzdata.zone_list(), do: [], else: [{field, "is not a valid timezone"}]
    end)
  end
end
