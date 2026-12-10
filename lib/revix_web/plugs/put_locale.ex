defmodule RevixWeb.Plugs.PutLocale do
  @moduledoc """
  Makes the request path's locale current, and assigns it as `@locale` and
  the path and query as `@current_path` for the language menu.
  LiveViews get it from `RevixWeb.Live.Locale`.
  """

  @behaviour Plug

  import Plug.Conn

  alias RevixWeb.Locale

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    locale = Locale.path_locale(conn.request_path)
    Locale.put(locale)

    conn
    |> assign(:locale, locale)
    |> assign(:current_path, Locale.join_query(conn.request_path, conn.query_string))
  end
end
