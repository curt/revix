defmodule RevixWeb.EntryHistoryComponents do
  @moduledoc "An entry's \"edited\" link to its revision history, and revision times."
  use RevixWeb, :html

  attr :entry, :map, required: true
  attr :edited_at, :any, required: true, doc: "a UTC datetime, or nil when never edited"
  attr :tz, :string, default: nil

  def edited_link(%{edited_at: nil} = assigns), do: ~H""

  def edited_link(assigns) do
    ~H"""
    <a href={~p"/entries/#{@entry.id}/history"} class="link text-base-content/70">
      edited <.local_time utc={@edited_at} tz={@tz} />
    </a>
    """
  end

  attr :utc, DateTime, required: true
  attr :tz, :string, default: nil

  def local_time(assigns) do
    assigns = assign(assigns, :local, shift(assigns.utc, assigns.tz))

    ~H"""
    <time datetime={DateTime.to_iso8601(@utc)}>{Calendar.strftime(@local, "%Y-%m-%d %H:%M %Z")}</time>
    """
  end

  defp shift(utc, nil), do: utc
  defp shift(utc, tz), do: DateTime.shift_zone!(utc, tz)
end
