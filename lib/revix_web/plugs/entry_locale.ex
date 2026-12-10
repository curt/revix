defmodule RevixWeb.Plugs.EntryLocale do
  @moduledoc """
  Owns where a reader entering at the unprefixed home page lands: the home
  page in their saved language (the `locale` cookie the language menu sets),
  or else in the language their browser prefers. A `?locale=` from the
  language menu saves the cookie, so the choice holds without scripts.
  Every other page keeps the language its URL names, so only this response
  varies and isn't cached.
  """

  @behaviour Plug

  import Plug.Conn

  alias RevixWeb.Locale

  @default Locale.default()
  @locales Locale.locales()
  @one_year 60 * 60 * 24 * 365

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%{request_path: "/", private: %{phoenix_format: "html"}} = conn, _opts) do
    conn = conn |> fetch_cookies() |> fetch_query_params()

    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("vary", "cookie, accept-language")
    |> enter(conn.query_params)
  end

  def call(conn, _opts), do: conn

  defp entry_locale(%{cookies: %{"locale" => locale}}) when locale in @locales, do: locale

  defp entry_locale(conn) do
    conn
    |> get_req_header("accept-language")
    |> List.first()
    |> Locale.preferred()
  end

  defp enter(conn, %{"locale" => locale}) when locale in @locales do
    conn
    |> put_resp_cookie("locale", locale,
      path: "/",
      max_age: @one_year,
      same_site: "Lax",
      http_only: false
    )
    |> redirect(locale, without_locale(conn.query_string))
  end

  defp enter(conn, _params), do: follow(conn, entry_locale(conn))

  defp follow(conn, locale) when locale in [nil, @default], do: conn
  defp follow(conn, locale), do: redirect(conn, locale, conn.query_string)

  defp redirect(conn, locale, query) do
    conn
    |> put_resp_header(
      "location",
      "/" |> Locale.localize_path(locale) |> Locale.join_query(query)
    )
    |> send_resp(302, "")
    |> halt()
  end

  defp without_locale(query) do
    query
    |> String.split("&")
    |> Enum.reject(&String.starts_with?(&1, "locale="))
    |> Enum.join("&")
  end
end
