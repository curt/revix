defmodule RevixWeb.RoutexBackend do
  @moduledoc """
  Owns the localized route branches: English at the top level, other
  locales under a language prefix (`/fr/…`), and the `~p` sigil that builds
  links in the current branch. `RevixWeb.Locale` sets that branch.
  """

  use Routex.Backend,
    extensions: [
      Routex.Extension.AttrGetters,
      Routex.Extension.Alternatives,
      Routex.Extension.Localize.Phoenix.Routes,
      Routex.Extension.VerifiedRoutes
    ],
    locales: RevixWeb.Locale.locales(),
    default_locale: RevixWeb.Locale.default(),
    locale_prefix_sources: :language,
    verified_sigil_routex: "~p",
    verified_sigil_phoenix: "~o",
    verified_url_routex: :url,
    verified_url_phoenix: :url_native,
    verified_path_routex: :path,
    verified_path_phoenix: :path_native
end
