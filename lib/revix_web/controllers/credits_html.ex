defmodule RevixWeb.CreditsHTML do
  use RevixWeb, :html

  embed_templates "credits_html/*"

  defp format_uptime(seconds) do
    days = div(seconds, 86_400)
    hours = div(rem(seconds, 86_400), 3600)
    minutes = div(rem(seconds, 3600), 60)
    secs = rem(seconds, 60)

    parts =
      [{days, "d"}, {hours, "h"}, {minutes, "m"}, {secs, "s"}]
      |> Enum.reject(fn {val, _} -> val == 0 end)
      |> Enum.map(fn {val, unit} -> "#{val}#{unit}" end)

    case parts do
      [] -> "0s"
      _ -> Enum.join(parts, " ")
    end
  end

  defp format_bytes(bytes) when bytes >= 1_073_741_824,
    do: gettext("%{size} GB", size: Float.round(bytes / 1_073_741_824, 1))

  defp format_bytes(bytes) when bytes >= 1_048_576,
    do: gettext("%{size} MB", size: Float.round(bytes / 1_048_576, 1))

  defp format_bytes(bytes) when bytes >= 1024,
    do: gettext("%{size} KB", size: Float.round(bytes / 1024, 1))

  defp format_bytes(bytes), do: gettext("%{size} B", size: bytes)
end
