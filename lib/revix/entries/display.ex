defmodule Revix.Entries.Display do
  @moduledoc """
  Human-readable HTML for showing an entry, such as a checkin's place and
  time. Text from people or OpenStreetMap is escaped.
  """

  def checkin_display_content(%{content: content, content_html: html} = checkin)
      when is_binary(content) and content != "" do
    if String.trim(content) != "",
      do: html || escape(content),
      else: checkin_display_content(%{checkin | content: nil})
  end

  def checkin_display_content(checkin) do
    place =
      get_in(checkin, [Access.key(:place), Access.key(:name)]) ||
        Map.get(checkin, :name) ||
        "somewhere"

    place
    |> checkin_place_time_string(checkin_time_string(checkin))
    |> escape()
  end

  defp checkin_time_string(%{starts_at_local: local, starts_tz: tz} = checkin)
       when not is_nil(local) and not is_nil(tz) do
    formatted_time =
      checkin
      |> Map.get(:starts_at_utc)
      |> local_datetime(local, tz)
      |> Calendar.strftime("%H:%M %Z")

    "#{Calendar.strftime(local, "%Y-%m-%d")} #{formatted_time}"
  end

  defp checkin_time_string(%{starts_at_utc: utc}) when not is_nil(utc) do
    Calendar.strftime(utc, "%Y-%m-%d %H:%M UTC")
  end

  defp checkin_time_string(_), do: nil

  # The UTC instant settles a wall time that DST makes happen twice.
  defp local_datetime(nil, local, tz), do: Revix.LocalTime.to_datetime(local, tz)
  defp local_datetime(utc, _local, tz), do: DateTime.shift_zone!(utc, tz)

  defp checkin_place_time_string(place, nil), do: "Checked into #{place}."
  defp checkin_place_time_string(place, time), do: "Checked into #{place} #{time}."

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
