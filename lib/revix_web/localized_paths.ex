defmodule RevixWeb.LocalizedPaths do
  @moduledoc """
  Owns page links in the current locale: `RevixWeb.CanonicalRoutes`'s path
  builders with the locale's prefix, for links and redirects, and stored
  page URLs moved to the locale when they're this site's. Canonical
  URIs and URLs stay with `CanonicalRoutes`.
  """

  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Locale

  @paths [
    place_path: 1,
    place_path: 2,
    place_path: 5,
    checkin_path: 1,
    checkin_path: 2,
    checkin_path: 5,
    post_path: 1,
    person_path: 1,
    person_path: 2,
    tag_path: 1,
    note_path: 1
  ]

  @doc false
  def paths, do: @paths

  for {name, arity} <- @paths do
    args = Macro.generate_arguments(arity, __MODULE__)

    def unquote(name)(unquote_splicing(args)),
      do: CanonicalRoutes |> apply(unquote(name), unquote(args)) |> Locale.localize_path()
  end

  @doc "A stored URL in the current locale if it's one of this site's pages."
  def localized_url(nil), do: nil

  def localized_url(url) do
    base = CanonicalRoutes.absolute_url("")
    localize_local(url, url == base or String.starts_with?(url, base <> "/"))
  end

  defp localize_local(url, true), do: Locale.localize_url(url)
  defp localize_local(url, false), do: url
end
