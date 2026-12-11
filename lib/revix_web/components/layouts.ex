defmodule RevixWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use RevixWeb, :html

  alias Phoenix.LiveView.JS
  alias Revix.People.Scope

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

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="navbar px-4 sm:px-6 lg:px-8 bg-base-100 shadow-sm">
      <nav class="navbar-start">
        <div class="relative">
          <button
            type="button"
            aria-label="Menu"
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
              new_label="New post"
            >
              Posts
            </.menu_entry>
            <.menu_entry
              href={~p"/checkins"}
              new_href={@current_scope && ~p"/checkins/new"}
              new_label="New check-in"
            >
              Check-ins
            </.menu_entry>
            <.menu_entry
              href={~p"/places"}
              new_href={Scope.owner?(@current_scope) && ~p"/places/new"}
              new_label="New place"
            >
              Places
            </.menu_entry>
            <.menu_entry
              href={~p"/traces"}
              new_href={Scope.contributor?(@current_scope) && ~p"/traces/new"}
              new_label="Upload trace"
            >
              Traces
            </.menu_entry>
            <%= if @current_scope do %>
              <li>
                <.link href={~p"/following"}>Following</.link>
              </li>
              <li>
                <span class="text-accent">Settings</span>
                <ul>
                  <li><.link href={~p"/people/settings"}>Profile</.link></li>
                  <li><.link href={~p"/settings/notifications"}>Notifications</.link></li>
                </ul>
              </li>
              <li :if={Scope.owner?(@current_scope)}>
                <span class="text-accent">Admin</span>
                <ul>
                  <li><.link href={~p"/pings"}>Pings</.link></li>
                  <li><.link href={~p"/fetch"}>Fetch</.link></li>
                  <li><.link href={~p"/settings/site"}>Site</.link></li>
                  <li><.link href={~p"/settings/blocks"}>Blocks</.link></li>
                  <li><.link href={~p"/settings/tokens"}>Tokens</.link></li>
                </ul>
              </li>
              <li><.link href={~p"/credits"}>Credits</.link></li>
              <li>
                <.link href={~p"/people/signout"} method="delete">Sign out</.link>
              </li>
            <% else %>
              <li><.link href={~p"/credits"}>Credits</.link></li>
              <li>
                <.link href={~p"/people/signin"}>Sign in</.link>
              </li>
            <% end %>
          </ul>
        </div>
        <.link href={~p"/"} class="font-semibold pl-2">{@site.title}</.link>
      </nav>
      <div class="navbar-end">
        <ul class="flex flex-column px-1 space-x-4 items-center">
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
            <.theme_toggle />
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
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="We can't find the internet"
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect…
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong"
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect…
      </.flash>
    </div>
    """
  end

  defp s3_asset_host, do: Application.get_env(:waffle, :asset_host)

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="pointer-events-none absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        type="button"
        aria-label="System theme"
        aria-pressed="true"
        data-phx-theme="system"
        phx-mounted={JS.ignore_attributes(["aria-pressed"])}
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        type="button"
        aria-label="Light theme"
        aria-pressed="false"
        data-phx-theme="light"
        phx-mounted={JS.ignore_attributes(["aria-pressed"])}
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        type="button"
        aria-label="Dark theme"
        aria-pressed="false"
        data-phx-theme="dark"
        phx-mounted={JS.ignore_attributes(["aria-pressed"])}
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end

  # Names you in the header by display name or @username, never by email: the
  # header is visible to anyone looking over your shoulder or at a screen share.
  defp header_name(%{display_name: name}) when is_binary(name) and name != "", do: name

  defp header_name(%{username: username}) when is_binary(username) and username != "",
    do: "@" <> username

  defp header_name(_person), do: nil
end
