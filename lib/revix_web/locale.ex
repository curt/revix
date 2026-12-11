defmodule RevixWeb.Locale do
  @moduledoc """
  Owns the interface locales: which exist, the default, each one's name in
  its own language, how a path's prefix names its locale, and setting the
  current one for Gettext and `~p`.
  """

  alias Routex.Extension.Localize.Phoenix.Parser

  @default "en"
  @names %{"en" => "English", "fr" => "Français"}
  @locales [@default | @names |> Map.keys() |> List.delete(@default) |> Enum.sort()]

  def default, do: @default

  def locales, do: @locales

  def name(locale), do: Map.fetch!(@names, locale)

  @doc """
  Splits a known locale prefix off a path: `"/fr/posts"` gives
  `{"fr", "/posts"}`, and an unprefixed path gives `{nil, path}`.
  """
  def split_path(path) do
    {route, query} = split_query(path)

    route
    |> String.split("/", parts: 3)
    |> split_segments(path, query)
  end

  defp split_segments(["", locale], _path, query) when locale in @locales,
    do: {locale, "/" <> query}

  defp split_segments(["", locale, rest], _path, query) when locale in @locales,
    do: {locale, "/" <> rest <> query}

  defp split_segments(_segments, path, _query), do: {nil, path}

  def path_locale(path) do
    {locale, _rest} = split_path(path)
    locale || @default
  end

  @doc "Adds `locale`'s prefix to an unprefixed path."
  def localize_path(path, locale \\ current())

  def localize_path(path, @default), do: path

  def localize_path(path, locale) do
    path
    |> split_query()
    |> prefix(locale)
  end

  defp prefix({"/", query}, locale), do: "/" <> locale <> query
  defp prefix({route, query}, locale), do: "/" <> locale <> route <> query

  @doc "Adds `locale`'s prefix to an absolute URL's path."
  def localize_url(url, locale \\ current())

  def localize_url(url, @default), do: url

  def localize_url(url, locale) do
    uri = URI.parse(url)
    path = localize_path(uri.path || "/", locale)
    URI.to_string(%{uri | path: path})
  end

  @doc "The path in every locale, given its version in any of them."
  def alternates(path) do
    {_locale, unprefixed} = split_path(path)
    Enum.map(@locales, &{&1, localize_path(unprefixed, &1)})
  end

  @doc "Appends a raw query string to `path`, if there is one."
  def join_query(path, query) when query in [nil, ""], do: path
  def join_query(path, query), do: path <> "?" <> query

  @doc "Makes `locale` current for Gettext and the `~p` route branch."
  def put(locale) do
    Gettext.put_locale(RevixWeb.Gettext, locale)
    Routex.Utils.process_put_branch(Enum.find_index(@locales, &(&1 == locale)))
    :ok
  end

  def current, do: Gettext.get_locale(RevixWeb.Gettext)

  @doc "The supported language an `Accept-Language` header ranks highest, or nil."
  def preferred(header) when is_binary(header) do
    header
    |> Parser.parse_accept_language()
    |> Enum.filter(&(&1.quality > 0 and &1.language in @locales))
    |> Enum.sort_by(& &1.quality, :desc)
    |> first_language()
  end

  def preferred(nil), do: nil

  defp first_language([%{language: language} | _rest]), do: language
  defp first_language([]), do: nil

  defp split_query(path), do: path |> String.split("?", parts: 2) |> query_parts()

  defp query_parts([route, query]), do: {route, "?" <> query}
  defp query_parts([route]), do: {route, ""}
end
