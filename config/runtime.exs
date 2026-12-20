import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/revix start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :revix, RevixWeb.Endpoint, server: true
end

# Tests bind a free port; see config/test.exs.
if config_env() != :test do
  config :revix, RevixWeb.Endpoint,
    http: [port: String.to_integer(System.get_env("PORT", "4000"))]
end

# Overpass API base URL (e.g. a keyed provider); `/interpreter` is appended
# and trailing slashes are ignored. Defaults to https://overpass-api.de/api.
if overpass_api_url = System.get_env("OVERPASS_API_URL") do
  config :revix, :overpass, api_url: overpass_api_url
end

# Optional bearer token for Overpass endpoints that require authentication.
# Sent as an Authorization header and never logged. Only used when
# OVERPASS_API_URL is also set to an https URL, so it never reaches the public
# default endpoint or travels unencrypted.
if overpass_api_bearer_token = System.get_env("OVERPASS_API_BEARER_TOKEN") do
  config :revix, :overpass, bearer_token: overpass_api_bearer_token
end

# Days after publication that edits still push Updates and companion-tag
# notifications; older entries change quietly. Defaults to 30.
if update_push_max_age_days = System.get_env("UPDATE_PUSH_MAX_AGE_DAYS") do
  config :revix, :federation,
    update_push_max_age_days: String.to_integer(update_push_max_age_days)
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :revix, Revix.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  # Every federated URI is minted on this host, so a wrong default would be
  # permanent.
  host =
    System.get_env("REVIX_HOST") ||
      raise "environment variable REVIX_HOST is missing. Set it to the site's public host name."

  if proxies = System.get_env("TRUSTED_PROXY_IPS") do
    ips =
      for proxy <- String.split(proxies, ",", trim: true) do
        case proxy |> String.trim() |> String.to_charlist() |> :inet.parse_address() do
          {:ok, ip} -> ip
          {:error, _} -> raise "TRUSTED_PROXY_IPS must contain only comma-separated IP addresses"
        end
      end

    config :revix, :trusted_proxy_ips, ips
  end

  config :revix, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :revix, RevixWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :revix, RevixWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :revix, RevixWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  config :revix, :follows, auto_accept: System.get_env("AUTO_ACCEPT_FOLLOWS", "true") == "true"

  config :revix, Revix.Vault,
    ciphers: [
      default:
        {Cloak.Ciphers.AES.GCM,
         tag: "AES.GCM.V1",
         key:
           Base.decode64!(
             System.get_env("CLOAK_KEY") ||
               raise("environment variable CLOAK_KEY is missing.")
           )}
    ]

  bucket = System.fetch_env!("AWS_S3_BUCKET")
  region = System.fetch_env!("AWS_S3_REGION")

  config :waffle,
    storage: Waffle.Storage.S3,
    bucket: bucket,
    virtual_host: true,
    asset_host: "https://#{bucket}.s3.#{region}.amazonaws.com"

  config :revix, Revix.Mailer,
    adapter: Swoosh.Adapters.ExAwsAmazonSES,
    region: region

  config :revix, :sender,
    name: System.get_env("MAIL_SENDER_NAME") || "Revix",
    email: System.get_env("MAIL_SENDER_EMAIL") || "noreply@#{host}"
end

# SMTP mail delivery. When SMTP_HOST is set, the mailer switches from its
# environment default (Local in dev, SES in prod) to the SMTP adapter.
#
# With SMTP_STARTUP_CHECK=true, Revix.Application probes the relay at boot
# (handshake + auth, no mail sent) and aborts startup if the probe fails.
# Migrations only load the app, so they never probe. Skipped in test.
if config_env() != :test do
  if smtp = Revix.MailerConfig.smtp_config() do
    config :revix, Revix.Mailer, smtp

    if Revix.MailerConfig.startup_check?() do
      config :revix, :mailer_startup_check, smtp
    end
  end
end
