defmodule RevixWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use RevixWeb, :html

  alias Phoenix.LiveView.JS
  alias Revix.People.Scope
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Locale
  alias RevixWeb.LocalizedPaths

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  attr :site, Revix.Sites.Site, required: true, doc: "the current site settings"

  attr :current_path, :string,
    default: nil,
    doc: "the page's path, which the language menu links in each locale"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="navbar px-4 sm:px-6 lg:px-8 bg-base-100 shadow-sm">
      <nav class="navbar-start w-auto min-w-0 flex-1">
        <div class="relative shrink-0">
          <button
            type="button"
            aria-label={gettext("Menu")}
            aria-controls="site-menu"
            aria-expanded="false"
            phx-mounted={JS.ignore_attributes(["aria-expanded"])}
            class="btn btn-ghost btn-circle"
          >
            <.icon name="hero-bars-3" class="size-5" />
          </button>
          <ul
            id="site-menu"
            hidden
            phx-mounted={JS.ignore_attributes(["hidden"])}
            class="menu absolute top-full left-0 z-[1100] mt-3 max-h-[calc(100dvh-5rem)] w-52 flex-nowrap overflow-y-auto rounded-box bg-base-200 p-2 shadow"
          >
            <.menu_entry
              href={~p"/posts"}
              new_href={Scope.owner?(@current_scope) && ~p"/posts/new"}
              new_label={gettext("New post")}
            >
              {gettext("Posts")}
            </.menu_entry>
            <.menu_entry
              href={~p"/checkins"}
              new_href={@current_scope && ~p"/checkins/new"}
              new_label={gettext("New check-in")}
            >
              {gettext("Check-ins")}
            </.menu_entry>
            <.menu_entry
              href={~p"/places"}
              new_href={Scope.owner?(@current_scope) && ~p"/places/new"}
              new_label={gettext("New place")}
            >
              {gettext("Places")}
            </.menu_entry>
            <.menu_entry
              href={~p"/traces"}
              new_href={Scope.contributor?(@current_scope) && ~p"/traces/new"}
              new_label={gettext("Upload trace")}
            >
              {gettext("Traces")}
            </.menu_entry>
            <%= if @current_scope do %>
              <li>
                <.link href={~p"/following"}>{gettext("Following")}</.link>
              </li>
              <li>
                <span class="text-accent">{gettext("Settings")}</span>
                <ul>
                  <li><.link href={~p"/people/settings"}>{gettext("Profile")}</.link></li>
                  <li>
                    <.link href={~p"/settings/notifications"}>{gettext("Notifications")}</.link>
                  </li>
                  <li><.link href={~p"/settings/apps"}>{gettext("Apps")}</.link></li>
                </ul>
              </li>
              <li :if={Scope.owner?(@current_scope)}>
                <span class="text-accent">{gettext("Admin")}</span>
                <ul>
                  <li><.link href={~p"/pings"}>{gettext("Pings")}</.link></li>
                  <li><.link href={~p"/fetch"}>{gettext("Fetch")}</.link></li>
                  <li><.link href={~p"/settings/site"}>{gettext("Site")}</.link></li>
                  <li><.link href={~p"/settings/people"}>{gettext("People")}</.link></li>
                  <li><.link href={~p"/settings/blocks"}>{gettext("Blocks")}</.link></li>
                  <li><.link href={~p"/settings/tokens"}>{gettext("Tokens")}</.link></li>
                </ul>
              </li>
              <li><.link href={~p"/credits"}>{gettext("Credits")}</.link></li>
              <li>
                <.link href={~p"/people/signout"} method="delete">{gettext("Sign out")}</.link>
              </li>
            <% else %>
              <li><.link href={~p"/credits"}>{gettext("Credits")}</.link></li>
              <li>
                <.link href={~p"/people/signin"}>{gettext("Sign in")}</.link>
              </li>
            <% end %>
          </ul>
        </div>
        <.link href={~p"/"} class="font-semibold pl-2 leading-tight line-clamp-2">{@site.title}</.link>
      </nav>
      <div class="navbar-end w-auto shrink-0">
        <ul class="flex px-1 space-x-2 sm:space-x-4 items-center">
          <li>
            <.language_menu current_path={@current_path} />
          </li>
          <%= if @current_scope do %>
            <li :if={header_name(@current_scope.person)} class="hidden sm:block">
              {header_name(@current_scope.person)}
            </li>
            <li>
              <div class="avatar">
                <div class="w-8 rounded-full">
                  <.avatar_image person={@current_scope.person} />
                </div>
              </div>
            </li>
          <% end %>
          <li>
            <.theme_menu />
          </li>
        </ul>
      </div>
    </header>

    <main class="px-4 py-4 sm:px-6 lg:px-8">
      <div class="mx-auto max-w-5xl space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  attr :href, :string, required: true
  attr :new_href, :any, default: nil, doc: "where the plus link creates one; none when falsy"
  attr :new_label, :string, default: nil
  slot :inner_block, required: true

  defp menu_entry(assigns) do
    ~H"""
    <li class="flex-row flex-nowrap items-center">
      <.link href={@href} class="grow">{render_slot(@inner_block)}</.link>
      <.link
        :if={@new_href}
        href={@new_href}
        aria-label={@new_label}
        class="btn btn-ghost btn-square size-10 hover:bg-base-content/10 hover:border-transparent"
      >
        <.icon name="hero-plus" class="size-5" />
      </.link>
    </li>
    """
  end

  @doc """
  Shows the flash group with standard titles and content, stacked so no
  notice covers another, and above maps, whose controls reach z-index 800.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite" class="toast toast-top toast-end top-16 z-[1100]">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect…")}
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect…")}
      </.flash>
    </div>
    """
  end

  defp s3_asset_host, do: Application.get_env(:waffle, :asset_host)

  @doc """
  The root layout's `<link>`s: the page's own, with the canonical one moved
  to the current locale, then the page in every locale as `hreflang`
  alternates, the default locale also standing for `x-default`. The
  alternates follow the canonical page when there is one, else the current
  path.
  """
  def head_links(links, current_path) do
    Enum.map(links, &localize_canonical/1) ++
      alternate_links(canonical_path(links) || current_path)
  end

  defp canonical_path(links) do
    links
    |> Enum.find_value(fn link -> link.rel == "canonical" && link.href end)
    |> local_path()
  end

  defp local_path(nil), do: nil

  defp local_path(url) do
    uri = URI.parse(url)
    URI.to_string(%URI{path: uri.path || "/", query: uri.query})
  end

  defp localize_canonical(%{rel: "canonical", href: href} = link),
    do: %{link | href: Locale.localize_url(href)}

  defp localize_canonical(link), do: link

  @doc "The page's `<meta property>` pairs, with `og:url` moved to the current locale."
  def head_meta(nil), do: []
  def head_meta(meta), do: Enum.map(meta, &localize_og_url/1)

  defp localize_og_url({"og:url", url}), do: {"og:url", LocalizedPaths.localized_url(url)}
  defp localize_og_url(pair), do: pair

  @page_url_keys ["url", "mainEntityOfPage", "item"]

  @doc "The page's JSON-LD, with this site's page URLs moved to the current locale."
  def json_ld(data) when is_map(data),
    do: Map.new(data, fn {key, value} -> {key, json_ld_value(key, value)} end)

  def json_ld(data) when is_list(data), do: Enum.map(data, &json_ld/1)
  def json_ld(data), do: data

  defp json_ld_value(key, url) when key in @page_url_keys and is_binary(url),
    do: LocalizedPaths.localized_url(url)

  defp json_ld_value(_key, value), do: json_ld(value)

  defp alternate_links(nil), do: []

  defp alternate_links(current_path) do
    [{_default, default_path} | _rest] = alternates = Locale.alternates(current_path)

    for {hreflang, path} <- alternates ++ [{"x-default", default_path}],
        do: %{rel: "alternate", hreflang: hreflang, href: CanonicalRoutes.absolute_url(path)}
  end

  @doc """
  Links the current page in each locale, named in its own language. Choosing
  one also saves it as the reader's preference (see `assets/js/app.js`).
  """
  attr :current_path, :string, default: nil

  def language_menu(assigns) do
    assigns =
      assign(assigns,
        current: Locale.current(),
        alternates: Enum.map(Locale.alternates(assigns.current_path || "/"), &menu_choice/1)
      )

    ~H"""
    <details id="language-menu" class="dropdown dropdown-end">
      <summary class="btn btn-ghost btn-sm gap-0.5 px-1.5" aria-label={gettext("Language")}>
        <.icon name="hero-language" class="size-5" />
        <span class="uppercase hidden sm:inline">{@current}</span>
      </summary>
      <ul class="menu dropdown-content z-[1100] mt-2 w-36 rounded-box bg-base-200 p-2 shadow">
        <li :for={{locale, path} <- @alternates}>
          <a
            href={path}
            hreflang={locale}
            lang={locale}
            data-locale-choice={locale}
            aria-current={locale == @current && "true"}
          >
            {Locale.name(locale)}
          </a>
        </li>
      </ul>
    </details>
    """
  end

  # Without scripts no cookie records the choice, and the unprefixed home page
  # would send the reader back to their browser's language;
  # `Plugs.EntryLocale` saves a `?locale=` instead.
  # Only the default locale's home page is unprefixed.
  defp menu_choice({locale, "/"}), do: {locale, "/?locale=" <> locale}
  defp menu_choice({locale, "/?" <> query}), do: {locale, "/?" <> query <> "&locale=" <> locale}
  defp menu_choice(alternate), do: alternate

  @doc """
  Provides the system, light and dark theme dropdown; its button shows the
  current theme's icon.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_menu(assigns) do
    ~H"""
    <details id="theme-menu" class="dropdown dropdown-end">
      <summary class="btn btn-ghost btn-sm px-1.5" aria-label={gettext("Theme")}>
        <.icon name="hero-computer-desktop" class="size-5 [[data-theme]_&]:hidden" />
        <.icon name="hero-sun" class="size-5 hidden [[data-theme=light]_&]:inline-block" />
        <.icon name="hero-moon" class="size-5 hidden [[data-theme=dark]_&]:inline-block" />
      </summary>
      <ul class="menu dropdown-content z-[1100] mt-2 w-48 rounded-box bg-base-200 p-2 shadow">
        <.theme_choice theme="system" icon="hero-computer-desktop-micro" pressed="true">
          {gettext("System theme")}
        </.theme_choice>
        <.theme_choice theme="light" icon="hero-sun-micro">{gettext("Light theme")}</.theme_choice>
        <.theme_choice theme="dark" icon="hero-moon-micro">{gettext("Dark theme")}</.theme_choice>
      </ul>
    </details>
    """
  end

  attr :theme, :string, required: true
  attr :icon, :string, required: true
  attr :pressed, :string, default: "false"
  slot :inner_block, required: true

  defp theme_choice(assigns) do
    ~H"""
    <li>
      <button
        type="button"
        class="aria-pressed:bg-base-300"
        aria-pressed={@pressed}
        data-phx-theme={@theme}
        phx-mounted={JS.ignore_attributes(["aria-pressed"])}
      >
        <.icon name={@icon} class="size-4" />
        {render_slot(@inner_block)}
      </button>
    </li>
    """
  end

  # Names you in the header by display name or @username, never by email: the
  # header is visible to anyone looking over your shoulder or at a screen share.
  defp header_name(%{display_name: name}) when is_binary(name) and name != "", do: name

  defp header_name(%{username: username}) when is_binary(username) and username != "",
    do: "@" <> username

  defp header_name(_person), do: nil
end
