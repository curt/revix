defmodule RevixWeb.Live.BrowserTimezone do
  @moduledoc """
  Reads the browser's IANA timezone from the LiveView connect params.

  `app.js` sends it with every join, rejoins included, so a LiveView has it
  at mount and keeps it across reconnects. Call only from a root LiveView's
  `mount/3`.
  """

  @fallback "Etc/UTC"

  def from_connect_params(socket) do
    socket
    |> Phoenix.LiveView.get_connect_params()
    |> zone_param()
  end

  defp zone_param(%{"timezone" => tz}) when is_binary(tz),
    do: known_zone(tz, Tzdata.zone_exists?(tz))

  defp zone_param(_params), do: @fallback

  defp known_zone(tz, true), do: tz
  defp known_zone(_tz, false), do: @fallback
end
