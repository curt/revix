defmodule RevixWeb.TraceComponents do
  @moduledoc "Lists and formatting shared by the pages that show traces."
  use Phoenix.Component
  import RevixWeb.CoreComponents, only: [icon: 1]
  import RevixWeb.ActivityComponents, only: [avatar_image: 1]
  use RevixWeb, :localized_routes
  use Gettext, backend: RevixWeb.Gettext

  alias Revix.Traces
  alias Revix.Uploaders.Gpx

  @doc """
  A distance in meters, as meters when it would round to less than 1.0 km
  (under 950 m) and as kilometers to one decimal otherwise.
  """
  def format_distance(meters) when meters < 950, do: "#{round(meters)} m"
  def format_distance(meters), do: "#{:erlang.float_to_binary(meters / 1000, decimals: 1)} km"

  @doc "Why a GPX upload was refused, for the person who chose the file."
  def upload_error_message(:too_large), do: gettext("File is too large (max 20MB)")
  def upload_error_message(:too_many_files), do: gettext("Too many files")
  def upload_error_message(:not_accepted), do: gettext("Only GPX files can be uploaded")

  def upload_error_message(error),
    do: gettext("Upload error: %{error}", error: inspect(error))

  @doc """
  Waypoints in time order, untimed ones last. The sort is stable, so ties
  keep their stored order.
  """
  def waypoints_by_time(waypoints), do: Enum.sort_by(waypoints, &time_key(&1.time_utc))

  defp time_key(nil), do: {1, 0}
  defp time_key(time), do: {0, DateTime.to_unix(time, :microsecond)}

  @doc """
  When a recording gap ended, in `tz`: the time alone when it ended on the
  local day it began, and with its date when it ended on another.
  """
  def format_gap_end(%DateTime{} = from, %DateTime{} = to, tz) do
    to_local = DateTime.shift_zone!(to, tz)

    gap_end(
      DateTime.to_date(DateTime.shift_zone!(from, tz)) == DateTime.to_date(to_local),
      to_local
    )
  end

  defp gap_end(true, local), do: Calendar.strftime(local, "%H:%M %Z")
  defp gap_end(false, local), do: Calendar.strftime(local, "%Y-%m-%d %H:%M %Z")

  @doc "A waypoint's kind as a label."
  def kind_label(:start), do: gettext("Start")
  def kind_label(:end), do: gettext("End")
  def kind_label(:stop), do: gettext("Stop")
  def kind_label(:marked), do: gettext("Waypoint")
  def kind_label(:gap), do: gettext("Recording gap")

  @doc """
  The traces as `<.map traces={...}>` draws them: each normalized GPX file's
  URL, the trace's time zone, and its waypoints' ids with the place linked
  from each (or nil), in position order. The GPX names each waypoint's id,
  so the map matches them by id.
  """
  def map_traces(traces) do
    traces
    |> Traces.with_waypoint_places()
    |> Enum.map(fn trace ->
      %{
        url: Gpx.public_url(trace, :file),
        timezone: trace.starts_tz,
        waypoints: Enum.map(trace.waypoints, &%{id: &1.id, place: place_url(&1.place)})
      }
    end)
  end

  defp place_url(nil), do: nil
  defp place_url(place), do: place.url

  attr :traces, :list, required: true
  attr :title, :string, default: nil
  attr :class, :string, default: nil, doc: ~s(extra classes, e.g. "h-feed")
  attr :item_class, :string, default: nil, doc: ~s(extra classes for each trace, e.g. "h-entry")

  @doc """
  An inline list of traces: author avatar, name, start date, and distance,
  each linking to its page. Each trace's url and name are marked as mf2
  properties only when `item_class` gives it a microformat of its own, so they
  never attach to the page's microformat.
  """
  def trace_list(assigns) do
    ~H"""
    <div :if={@traces != []} class={["my-4 text-sm", @class]}>
      <h2 :if={@title} class="mt-0 mb-1 text-sm font-semibold text-base-content">{@title}</h2>
      <p class="leading-8">
        <span :for={trace <- @traces} class={["inline-block mr-4", @item_class]}>
          <a
            href={~p"/traces/#{trace.id}"}
            class={["inline-block py-1 -my-1", @item_class && "u-url"]}
          >
            <.avatar_image
              :if={trace.author}
              person={trace.author}
              class="inline-block w-5 h-5 rounded-full align-middle mr-1"
            /><span class={@item_class && "p-name"}>{trace.name}</span>
            <span class="text-base-content/60">
              {Calendar.strftime(trace.starts_at_local, "%Y-%m-%d")} · {format_distance(
                trace.distance_meters
              )}
            </span>
          </a>
        </span>
      </p>
    </div>
    """
  end

  attr :can_add, :boolean, required: true
  attr :available, :list, required: true
  attr :selected, :list, required: true
  attr :uploads, :any, default: nil, doc: "the `:gpx` upload, when the person may upload traces"
  attr :saves_immediately, :boolean, default: false

  @doc """
  The traces section of the post forms: the traces on the post, the person's
  other traces to add, and GPX files to upload. Hidden from people who may not
  add traces, unless the post already has some.
  """
  def traces_section(assigns) do
    assigns =
      assign(assigns, :options, Enum.reject(assigns.available, &selected?(&1, assigns.selected)))

    ~H"""
    <div :if={@can_add or @selected != []} id="traces-section">
      <h2 class="text-lg font-semibold mb-3">{gettext("Traces (optional)")}</h2>
      <p :if={@saves_immediately} class="text-sm text-base-content/70 mb-3" data-saves-immediately>
        {gettext("Trace changes save right away. You don't need to press Save.")}
      </p>
      <div id="selected-traces" class="flex flex-wrap gap-2 mb-2">
        <div
          :for={trace <- @selected}
          class="flex items-center gap-1 px-2 py-1 bg-base-200 rounded-full text-sm"
        >
          <span>{trace.name}</span>
          <button
            type="button"
            phx-click="remove_trace"
            phx-value-id={trace.id}
            class="btn btn-xs btn-circle btn-ghost"
            aria-label={gettext("Remove %{name}", name: trace.name)}
          >
            <.icon name="hero-x-mark" class="w-3 h-3" />
          </button>
        </div>
      </div>
      <ul
        :if={@can_add and @options != []}
        id="trace-options"
        class="menu bg-base-200 rounded-box w-full mb-2"
      >
        <li :for={trace <- @options}>
          <button type="button" phx-click="add_trace" phx-value-id={trace.id}>
            {trace.name}
            <span class="text-base-content/60">
              {Calendar.strftime(trace.starts_at_local, "%Y-%m-%d")} · {format_distance(
                trace.distance_meters
              )}
            </span>
          </button>
        </li>
      </ul>
      <div :if={@uploads}>
        <label for={@uploads.ref} class="label mb-1">{gettext("Upload GPX files")}</label>
        <.live_file_input upload={@uploads} class="file-input file-input-bordered w-full" />
        <ul id="gpx-entries" class="mt-2 space-y-1">
          <li :for={entry <- @uploads.entries} class="flex items-center gap-2 text-sm">
            <span>{entry.client_name}</span>
            <button
              type="button"
              phx-click="cancel_trace_upload"
              phx-value-ref={entry.ref}
              class="btn btn-xs btn-ghost"
              aria-label={gettext("Remove %{name}", name: entry.client_name)}
            >
              <.icon name="hero-x-mark" class="w-3 h-3" />
            </button>
            <span :for={err <- upload_errors(@uploads, entry)} class="text-error">
              {upload_error_message(err)}
            </span>
          </li>
        </ul>
      </div>
    </div>
    """
  end

  defp selected?(trace, selected), do: Enum.any?(selected, &(&1.id == trace.id))
end
