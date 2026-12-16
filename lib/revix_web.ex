defmodule RevixWeb do
  @moduledoc """
  The entrypoint for defining your web interface, such
  as controllers, components, channels, and so on.

  This can be used in your application as:

      use RevixWeb, :controller
      use RevixWeb, :html

  The definitions below will be executed for every controller,
  component, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define additional modules and import
  those modules here.
  """

  def static_paths, do: ~w(assets fonts images favicon.ico)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      # Import common connection and controller functions to use in pipelines
      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html, :json]

      use Gettext, backend: RevixWeb.Gettext

      import Plug.Conn
      import RevixWeb.Controller.Helpers
      import Revix.ActivityPub
      import RevixWeb.CanonicalRoutes, unquote(canonical_import_opts())
      import RevixWeb.LocalizedPaths

      unquote(localized_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView

      unquote(sandbox_hook())

      unquote(html_helpers())
    end
  end

  # Browser tests share their Ecto sandbox with LiveViews.
  if Application.compile_env(:revix, :sql_sandbox) do
    defp sandbox_hook, do: quote(do: on_mount(RevixWeb.Live.Sandbox))
  else
    defp sandbox_hook, do: nil
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      # Import convenience functions from controllers
      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      # Include general helpers for rendering HTML
      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      # Translation
      use Gettext, backend: RevixWeb.Gettext

      # HTML escaping functionality
      import Phoenix.HTML
      # Core UI components
      import RevixWeb.CoreComponents
      # Activity feed components
      import RevixWeb.ActivityComponents
      import RevixWeb.EntryActionComponents
      import RevixWeb.PersonComponents
      import RevixWeb.PlaceComponents
      # Image dimension helpers
      import RevixWeb.ImageHelpers
      # View helpers
      import RevixWeb.View.Helpers
      # Trace lists and formatting
      import RevixWeb.TraceComponents
      # Canonical URIs and URLs; page paths in the current locale
      import RevixWeb.CanonicalRoutes, unquote(canonical_import_opts())
      import RevixWeb.LocalizedPaths

      # Common modules used in templates
      alias Phoenix.LiveView.JS
      alias RevixWeb.Layouts

      # Routes generation with the ~p sigil
      unquote(localized_routes())
    end
  end

  # `RevixWeb.LocalizedPaths` wraps these `CanonicalRoutes` builders. Kept here,
  # not there, so `use RevixWeb` (the router's too) runs without loading the
  # route modules, which would make every module compile-depend on all others.
  @localized_paths [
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
  def localized_paths, do: @localized_paths

  defp canonical_import_opts, do: [except: @localized_paths]

  # `~p` builds links in the current locale's branch; `~o` and
  # `verified_routes/0` build unlocalized paths, as canonical URIs need.
  def localized_routes do
    quote do
      unquote(verified_routes())

      import Phoenix.VerifiedRoutes,
        except: [sigil_p: 2, url: 1, url: 2, url: 3, path: 2, path: 3]

      import RevixWeb.Router.RoutexHelpers, only: :macros
      alias RevixWeb.Router.RoutexHelpers, as: Routes
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: RevixWeb.Endpoint,
        router: RevixWeb.Router,
        statics: RevixWeb.static_paths()
    end
  end

  @doc """
  When used, dispatch to the appropriate controller/live_view/etc.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
