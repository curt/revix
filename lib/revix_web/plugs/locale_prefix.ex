defmodule RevixWeb.Plugs.LocalePrefix do
  @moduledoc """
  Owns redirects off locale-prefixed URLs, before routing: the default
  locale's prefix (`/en/…`) moves permanently to the unprefixed path, and
  ActivityPub requests for another locale's page go to its unlocalized URL,
  the only one objects are served from.
  """

  @behaviour Plug

  import Plug.Conn

  alias RevixWeb.Locale

  @default Locale.default()
  @activity_types ["application/activity+json", "application/ld+json"]

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%{method: method} = conn, _opts) when method in ["GET", "HEAD"] do
    {locale, rest} = Locale.split_path(conn.request_path)
    redirect_prefixed(conn, locale, rest)
  end

  def call(conn, _opts), do: conn

  defp redirect_prefixed(conn, nil, _rest), do: conn
  defp redirect_prefixed(conn, @default, rest), do: redirect(conn, 301, rest)

  # ActivityPub clients get a redirect where browsers get the page, so a
  # shared cache must key both on Accept.
  defp redirect_prefixed(conn, _locale, rest) do
    conn
    |> put_resp_header("vary", "accept")
    |> redirect_activity(activity_request?(conn), rest)
  end

  defp redirect_activity(conn, true, rest), do: redirect(conn, 302, rest)
  defp redirect_activity(conn, false, _rest), do: conn

  defp activity_request?(conn) do
    conn
    |> get_req_header("accept")
    |> Enum.any?(fn accept -> Enum.any?(@activity_types, &String.contains?(accept, &1)) end)
  end

  defp redirect(conn, status, path) do
    conn
    |> put_resp_header("location", path |> on_site() |> Locale.join_query(conn.query_string))
    |> send_resp(status, "")
    |> halt()
  end

  # `/en//host` would otherwise send `//host`, which browsers read as another
  # site; backslashes count as slashes too.
  defp on_site(path), do: String.replace(path, ~r{^[/\\]+}, "/")
end
