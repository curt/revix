defmodule RevixWeb.Router do
  use Routex.Router
  use RevixWeb, :router

  import RevixWeb.PersonAuth

  # Ahead of hooks that query, so browser tests share their Ecto sandbox.
  @sandbox_hooks if Application.compile_env(:revix, :sql_sandbox),
                   do: [RevixWeb.Live.Sandbox],
                   else: []

  pipeline :browser do
    plug :accepts, ["html", "json", "activity", "geo"]
    plug RevixWeb.Plugs.PutLocale
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {RevixWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug RevixWeb.Plugs.ContentSecurityPolicy
    plug :fetch_current_scope_for_person
    plug RevixWeb.Plugs.LoadSite
  end

  # :browser without CSRF protection or content negotiation, for RFC 8058
  # one-click POSTs from mail clients, whatever their Accept header; the signed
  # token in the path is the credential.
  pipeline :browser_without_csrf do
    plug :put_format, "html"
    plug RevixWeb.Plugs.PutLocale
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {RevixWeb.Layouts, :root}
    plug :put_secure_browser_headers
    plug RevixWeb.Plugs.ContentSecurityPolicy
    plug :fetch_current_scope_for_person
    plug RevixWeb.Plugs.LoadSite
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug RevixWeb.Plugs.RobotsHeader
  end

  pipeline :federation do
    plug :accepts, ["activity", "json"]
    plug RevixWeb.Plugs.RobotsHeader
  end

  # Feeds, discovery and sitemaps: no session, but the same safety headers.
  pipeline :public_files do
    plug :put_secure_browser_headers
  end

  pipeline :require_owner do
    plug :require_role, :owner
  end

  pipeline :import_api do
    plug RevixWeb.Plugs.ApiTokenAuth
  end

  pipeline :app_api do
    plug OpenApiSpex.Plug.PutApiSpec, module: RevixWeb.ApiSpec
  end

  pipeline :app_read do
    plug RevixWeb.Plugs.AppTokenAuth, scope: "read"
  end

  pipeline :app_write do
    plug RevixWeb.Plugs.AppTokenAuth, scope: "write"
  end

  pipeline :robots_noindex do
    plug RevixWeb.Plugs.RobotsHeader
  end

  pipeline :robots_index do
    plug RevixWeb.Plugs.RobotsHeader, allow_index: true
  end

  # Writes content brought in from another system; see Revix.Imports.
  scope "/api/import", RevixWeb do
    pipe_through [:api, :import_api]

    put "/places/:id", ImportController, :place
    put "/images/:id", ImportController, :image
    put "/people/:id", ImportController, :person
    put "/entries/:id", ImportController, :entry
  end

  # The app API; see RevixWeb.ApiSpec.
  scope "/api/v1" do
    pipe_through [:api, :app_api]

    get "/openapi.json", OpenApiSpex.Plug.RenderSpec, []
  end

  scope "/api/v1", RevixWeb.ApiV1 do
    pipe_through [:api, :app_api, :app_read]

    get "/me", MeController, :show
    get "/me/entries", MeController, :entries
    get "/places/nearby", PlaceController, :nearby
    get "/checkins/drafts", CheckinController, :drafts
    get "/posts/drafts", PostController, :drafts
    get "/timeline", TimelineController, :index
    get "/entries/:id", EntryController, :show
    get "/entries/:id/replies", EntryController, :replies
    get "/entries/:id/likes", EntryController, :likes
  end

  scope "/api/v1", RevixWeb.ApiV1 do
    pipe_through [:api, :app_api, :app_write]

    post "/places/resolve", PlaceController, :resolve
    post "/images", ImageController, :create
    post "/checkins", CheckinController, :create
    patch "/checkins/:id", CheckinController, :update
    post "/checkins/:id/publish", CheckinController, :publish
    post "/posts", PostController, :create
    patch "/posts/:id", PostController, :update
    post "/posts/:id/publish", PostController, :publish
    put "/entries/:id/like", LikeController, :update
    delete "/entries/:id/like", LikeController, :delete
    post "/entries/:id/replies", ReplyController, :create
  end

  # OAuth for native apps; see Revix.AppAuth. Consent is a browser page below.
  scope "/oauth", RevixWeb do
    pipe_through :api

    post "/token", OAuthTokenController, :token
    post "/revoke", OAuthTokenController, :revoke
  end

  preprocess_using RevixWeb.RoutexBackend do
    scope "/", RevixWeb do
      pipe_through [:browser, :robots_index]

      get "/", PageController, :index
    end

    scope "/", RevixWeb do
      pipe_through [:browser, :robots_noindex]

      get "/credits", CreditsController, :index
    end
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:revix, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    # The Swoosh mailbox viewer and LiveDashboard ship their own inline
    # scripts, so these dev-only tools run without the CSP header.
    pipeline :dev_tools do
      plug :drop_content_security_policy
    end

    scope "/dev" do
      pipe_through [:browser, :dev_tools]

      live_dashboard "/dashboard", metrics: RevixWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  preprocess_using RevixWeb.RoutexBackend do
    scope "/", RevixWeb do
      pipe_through [:browser, :redirect_if_person_is_authenticated, :robots_noindex]

      get "/people/register", PersonRegistrationController, :new
      post "/people/register", PersonRegistrationController, :create
    end

    scope "/", RevixWeb do
      pipe_through [:browser, :require_authenticated_person, :robots_noindex]

      get "/people/settings", PersonSettingsController, :edit
      put "/people/settings", PersonSettingsController, :update
      # Only a trace's author; Traces.reprocess_trace/2 checks.
      post "/traces/:id/reprocess", TraceController, :reprocess
      get "/people/settings/confirm/:token", PersonSettingsController, :confirm_email
      # Consent for an app's OAuth request; see Revix.AppAuth.
      get "/oauth/authorize", OAuthAuthorizeController, :new
      post "/oauth/authorize", OAuthAuthorizeController, :create

      live_session :authenticated,
        session: {RevixWeb.Live.Locale, :session, []},
        on_mount:
          @sandbox_hooks ++
            [
              RevixWeb.Live.Locale,
              {RevixWeb.Live.PersonAuth, :require_authenticated_person}
            ] do
        live "/checkins/new", CheckinNewLive, :new
        live "/checkins/:id/edit", CheckinEditLive, :edit
        # Open to every signed-in person: the fallback when /checkins/new can't
        # get a location. Editing and merging places stay owner-only.
        live "/places/:id/checkins/new", CheckinFromPlaceLive, :new
        live "/following", FollowingLive, :index
        live "/posts/:id/edit", PostEditLive, :edit
        # Contributors and owners only; TraceNewLive and TraceEditLive check the
        # role, and TraceEditLive the authorship, when they mount.
        live "/traces/new", TraceNewLive, :new
        live "/traces/:id/edit", TraceEditLive, :edit
        # Only a tag's author; TagEditLive checks when it mounts.
        live "/tags/:id/edit", TagEditLive, :edit
        live "/settings/notifications", NotificationSettingsLive, :edit
        live "/settings/apps", AppGrantsLive, :index
      end
    end

    # Owner-only: the plug guards the first page load and form posts, the
    # on_mount hooks guard the live connection.
    scope "/", RevixWeb do
      pipe_through [:browser, :require_authenticated_person, :require_owner, :robots_noindex]

      post "/checkins/:id/retransform_images", CheckinController, :retransform_images
      post "/posts/:id/retransform_images", PostController, :retransform_images
      post "/notes/:id/refetch", NoteController, :refetch

      live_session :owner,
        session: {RevixWeb.Live.Locale, :session, []},
        on_mount:
          @sandbox_hooks ++
            [
              RevixWeb.Live.Locale,
              {RevixWeb.Live.PersonAuth, :require_authenticated_person},
              {RevixWeb.Live.PersonAuth, :require_owner}
            ] do
        live "/places/new", PlaceNewLive, :new
        live "/places/:id/edit", PlaceEditLive, :edit
        live "/places/:id/merge", PlaceMergeLive, :merge
        live "/pings", PingsLive, :index
        live "/posts/new", PostNewLive, :new
        live "/settings/site", SiteSettingsLive, :edit
        live "/settings/people", PeopleLive, :index
        live "/settings/blocks", BlocksLive, :index
        live "/settings/tokens", ApiTokensLive, :index
        live "/fetch", RemoteFetchLive, :new
      end
    end
  end

  scope "/", RevixWeb do
    pipe_through :federation

    post "/people/:id/inbox", InboxController, :create
    get "/people/:id/followers", PersonCollectionController, :followers
    get "/people/:id/following", PersonCollectionController, :following
    get "/people/:id/outbox", PersonCollectionController, :outbox
    get "/people/:id/liked", PersonCollectionController, :liked
    get "/entries/:id/likes", EntryCollectionController, :likes
    get "/entries/:id/replies", EntryCollectionController, :replies
    get "/follows/:id", FollowController, :show
    get "/likes/:id", LikeController, :show
    get "/accepts/:id", AcceptController, :show
  end

  preprocess_using RevixWeb.RoutexBackend do
    scope "/", RevixWeb do
      pipe_through [:browser, :robots_noindex]

      get "/people/signin", PersonSessionController, :new
      get "/people/signin/:token", PersonSessionController, :confirm
      post "/people/signin", PersonSessionController, :create
      delete "/people/signout", PersonSessionController, :delete
    end

    scope "/", RevixWeb do
      pipe_through [:browser, :robots_noindex]

      get "/notes/:id", NoteController, :show
    end

    scope "/", RevixWeb do
      pipe_through [:browser_without_csrf, :robots_noindex]

      get "/notifications/unsubscribe/:token", DigestUnsubscribeController, :show
      post "/notifications/unsubscribe/:token", DigestUnsubscribeController, :create
    end
  end

  # Before the public pages, where "/tags/:id/:slug" would match these.
  scope "/", RevixWeb do
    pipe_through :public_files

    get "/tags/:id/feed.atom", TagFeedController, :atom
    get "/tags/:id/feed.rss", TagFeedController, :rss
  end

  preprocess_using RevixWeb.RoutexBackend do
    scope "/", RevixWeb do
      pipe_through [:browser, :robots_index]

      get "/people/:id", PersonController, :show
      get "/@:username", PersonController, :show
      get "/places", PlaceController, :index
      get "/checkins", CheckinController, :index
      get "/posts", PostController, :index
      get "/traces", TraceController, :index

      get "/places/:id", PlaceController, :show
      get "/places/:id/:slug", PlaceController, :show
      get "/places/:id/:country/:slug", PlaceController, :show
      get "/places/:id/:country/:city/:slug", PlaceController, :show
      get "/places/:id/:country/:secondary/:city/:slug", PlaceController, :show
      get "/checkins/:id", CheckinController, :show
      get "/checkins/:id/:slug", CheckinController, :show
      get "/checkins/:id/:country/:slug", CheckinController, :show
      get "/checkins/:id/:country/:city/:slug", CheckinController, :show
      get "/checkins/:id/:country/:secondary/:city/:slug", CheckinController, :show
      get "/posts/:id", PostController, :show
      get "/posts/:id/:year/:month/:day/:slug", PostController, :show
      get "/traces/:id", TraceController, :show
      get "/tags/:id", TagController, :show
      get "/tags/:id/:slug", TagController, :show
    end
  end

  scope "/", RevixWeb do
    pipe_through :public_files

    get "/.well-known/webfinger", WebfingerController, :show
    get "/.well-known/nodeinfo", NodeInfoController, :well_known
    get "/.well-known/oauth-authorization-server", OAuthTokenController, :metadata
    get "/nodeinfo/:version", NodeInfoController, :version
    get "/identicon/:id", IdenticonController, :show
    get "/feed.atom", FeedController, :index
    get "/feed.rss", FeedController, :rss
    get "/people/:id/feed.atom", PersonFeedController, :atom
    get "/people/:id/feed.rss", PersonFeedController, :rss
    get "/robots.txt", RobotsController, :index
    get "/sitemap.xml", SitemapController, :index
    get "/sitemap/places.xml", SitemapController, :places
    get "/sitemap/checkins.xml", SitemapController, :checkins
    get "/sitemap/posts.xml", SitemapController, :posts
    get "/sitemap/traces.xml", SitemapController, :traces
    get "/sitemap/tags.xml", SitemapController, :tags
  end

  if Application.compile_env(:revix, :dev_routes) do
    defp drop_content_security_policy(conn, _opts),
      do: Plug.Conn.delete_resp_header(conn, "content-security-policy")
  end
end
