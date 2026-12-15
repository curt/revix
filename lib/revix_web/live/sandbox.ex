defmodule RevixWeb.Live.Sandbox do
  @moduledoc """
  `on_mount` hook that lets a connected LiveView share a browser test's Ecto
  sandbox, read from the user agent `Phoenix.Ecto.SQL.Sandbox` metadata. Only
  attached when `:sql_sandbox` is configured.
  """

  import Phoenix.LiveView, only: [connected?: 1, get_connect_info: 2]

  def on_mount(:default, _params, _session, socket) do
    socket |> sandbox_metadata() |> Phoenix.Ecto.SQL.Sandbox.allow(Ecto.Adapters.SQL.Sandbox)
    {:cont, socket}
  end

  defp sandbox_metadata(socket) do
    if connected?(socket), do: get_connect_info(socket, :user_agent)
  end
end
