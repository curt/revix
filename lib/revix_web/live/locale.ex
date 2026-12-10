defmodule RevixWeb.Live.Locale do
  @moduledoc """
  Carries the page's locale and path into LiveViews: through the LiveView
  session, which survives reconnects, and an `on_mount` hook that makes the
  locale current for Gettext and `~p` and assigns `@locale` and
  `@current_path`. Routed LiveViews get the session entries from their
  `live_session` and follow the path through live navigation; LiveViews
  rendered with `live_render/3` get them from `session/1`.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Phoenix.LiveView
  alias RevixWeb.Locale

  @locales Locale.locales()

  def on_mount(:default, _params, session, socket) do
    locale = mount_locale(session, LiveView.connected?(socket))
    Locale.put(locale)

    socket =
      socket
      |> assign(:locale, locale)
      |> assign(:current_path, session["current_path"])
      |> track_path()

    {:cont, socket}
  end

  # The disconnected render runs in the request process, where
  # `RevixWeb.Plugs.PutLocale` already set the locale.
  defp mount_locale(%{"locale" => locale}, _connected?) when locale in @locales, do: locale
  defp mount_locale(_session, false), do: Locale.current()
  defp mount_locale(_session, true), do: Locale.default()

  defp track_path(%{router: nil} = socket), do: socket

  defp track_path(socket),
    do: LiveView.attach_hook(socket, __MODULE__, :handle_params, &handle_params/3)

  @doc false
  def handle_params(_params, uri, socket) do
    %URI{path: path, query: query} = URI.parse(uri)
    {:cont, assign(socket, :current_path, Locale.join_query(path, query))}
  end

  @doc "LiveView session entries for the request's locale and path."
  def session(conn),
    do: %{"locale" => conn.assigns.locale, "current_path" => conn.assigns.current_path}
end
