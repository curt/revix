defmodule RevixWeb.View.Helpers do
  @moduledoc """
  Formats dates and times for display: local times with their time zone
  abbreviation, and dates in the current locale.
  """

  use Gettext, backend: RevixWeb.Gettext

  @doc "A date such as “Dec 9, 2026”, ordered and named for the current locale."
  def format_date(date) do
    gettext_comment("Calendar.strftime/3 format for a short date.")

    Calendar.strftime(date, gettext("%b %-d, %Y"),
      abbreviated_month_names: &abbreviated_month_name/1
    )
  end

  defp abbreviated_month_name(1), do: gettext("Jan")
  defp abbreviated_month_name(2), do: gettext("Feb")
  defp abbreviated_month_name(3), do: gettext("Mar")
  defp abbreviated_month_name(4), do: gettext("Apr")
  defp abbreviated_month_name(5), do: pgettext("abbreviated month", "May")
  defp abbreviated_month_name(6), do: gettext("Jun")
  defp abbreviated_month_name(7), do: gettext("Jul")
  defp abbreviated_month_name(8), do: gettext("Aug")
  defp abbreviated_month_name(9), do: gettext("Sep")
  defp abbreviated_month_name(10), do: gettext("Oct")
  defp abbreviated_month_name(11), do: gettext("Nov")
  defp abbreviated_month_name(12), do: gettext("Dec")

  @doc """
  Formats a NaiveDateTime with its IANA timezone into a string with the
  timezone abbreviation. The abbreviation reflects DST when applicable
  (e.g. "EST" vs "EDT" for America/New_York).

  When a UTC datetime is provided, it is used to unambiguously resolve
  the timezone offset during DST fall-back transitions (when the same
  wall clock time occurs twice). Without one, such a time takes its earlier
  offset (see `Revix.LocalTime`).

  ## Examples

      iex> format_local_datetime(~N[2026-01-15 10:30:00], "America/New_York")
      "10:30 EST"

      iex> format_local_datetime(~N[2026-07-15 10:30:00], "America/New_York")
      "10:30 EDT"

      iex> format_local_datetime(~N[2026-10-25 02:30:00], "Europe/Paris", ~U[2026-10-25 00:30:00Z])
      "02:30 CEST"

      iex> format_local_datetime(~N[2026-10-25 02:30:00], "Europe/Paris", ~U[2026-10-25 01:30:00Z])
      "02:30 CET"
  """
  def format_local_datetime(%NaiveDateTime{} = local, tz) when is_binary(tz) do
    local
    |> Revix.LocalTime.to_datetime(tz)
    |> Calendar.strftime("%H:%M %Z")
  end

  def format_local_datetime(%NaiveDateTime{} = _local, tz, %DateTime{} = utc)
      when is_binary(tz) do
    utc
    |> DateTime.shift_zone!(tz)
    |> Calendar.strftime("%H:%M %Z")
  end

  @doc """
  Formats a UTC datetime as a `YYYY-MM-DD` date in the given IANA timezone,
  or in UTC when there is none.

  ## Examples

      iex> format_local_date(~U[2026-05-27 03:00:00Z], "America/Denver")
      "2026-05-26"

      iex> format_local_date(~U[2026-05-27 03:00:00Z], nil)
      "2026-05-27"
  """
  def format_local_date(%DateTime{} = utc, nil), do: Calendar.strftime(utc, "%Y-%m-%d")

  def format_local_date(%DateTime{} = utc, tz) when is_binary(tz) do
    utc
    |> DateTime.shift_zone!(tz)
    |> format_local_date(nil)
  end
end
