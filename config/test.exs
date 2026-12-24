import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :revix, Revix.Repo,
  username: "revix",
  password: System.get_env("POSTGRES_PASSWORD", "revix"),
  hostname: "localhost",
  port: System.get_env("POSTGRES_PORT"),
  database: "revix_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# Away from the dev server's uploads. Partitions run in one directory, so each
# needs its own.
config :waffle,
  storage_dir_prefix: "priv/waffle/test#{System.get_env("MIX_TEST_PARTITION")}"

# Browser tests need a server. Port 0 lets parallel suites coexist;
# generated URLs keep port 4000.
config :revix, RevixWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 0],
  url: [port: 4000],
  secret_key_base: "b5lwX7oSyOM9/PQlqxUfZn6/wfIyctI5qjDW7CfA3eBd/cMMdRiS3iZSDn5Mkmld",
  server: true

config :revix, :sql_sandbox, true

# In test we don't send emails
config :revix, Revix.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Stub Overpass HTTP calls in tests via Req.Test
config :revix, :overpass_req_plug, {Req.Test, :overpass}
config :revix, :overpass, retry_delay: 0

# Stub federation HTTP calls in tests via Req.Test
config :revix, :federation_req_plug, {Req.Test, :federation}

# Resolve federation hosts without DNS; see test/support/test_resolver.ex
config :revix, :dns_resolver, Revix.TestResolver
config :revix, :email_domain_resolver, Revix.EmailDomain.TestResolver

# Small puzzles and no minimum fill time keep signup tests fast.
config :revix, RevixWeb.Altcha, max_number: 1_000, min_age_ms: 0

# Stub inbound attachment downloads in tests via Req.Test
config :revix, :inbound_attachment_req_plug, {Req.Test, :inbound_attachment}

# Stub image download HTTP calls in import tests via Req.Test
config :revix, :import_req_plug, {Req.Test, :import}

# Use manual testing mode for Oban — jobs are enqueued but never auto-executed.
# Use perform_job/2 (via Oban.Testing) to run specific workers in tests.
config :revix, Oban, testing: :manual

# Fixed test-only key for Cloak vault (no CLOAK_KEY env var needed in test)
config :revix, Revix.Vault,
  ciphers: [
    default:
      {Cloak.Ciphers.AES.GCM,
       tag: "AES.GCM.V1", key: Base.decode64!("a9KFQ/0sX7+VUMTqfECbNlp8e3GAXGZ8OqnOV8rQxDI=")}
  ]

# Browser tests (`make browser-tests`); see test/support/browser_case.ex
config :phoenix_test,
  otp_app: :revix,
  playwright: [
    browser_pool: :chromium,
    browser_launch_timeout: 30_000,
    # Page loads on a busy machine or CI runner outlast the 2s default.
    timeout: 10_000,
    # Opening the first pages of a cold WebKit, 8 at once, outlasts even 10s.
    # These bound only page setup, not actions or assertions.
    browser_context_opts: [timeout: 30_000],
    browser_page_opts: [timeout: 30_000],
    # Lets LiveViews finish queries before the test's sandbox closes.
    ecto_sandbox_stop_owner_delay: 100,
    browser_pools: [
      [id: :chromium, browser: :chromium],
      [id: :webkit, browser: :webkit]
    ],
    screenshot: System.get_env("PW_SCREENSHOT", "false") in ~w(t true),
    trace: System.get_env("PW_TRACE", "false") in ~w(t true),
    screenshot_dir: "tmp/screenshots",
    trace_dir: "tmp/traces"
  ]

config :revix, RevixWeb.ApiV1.PlaceController, nearby_per_minute: 5
config :revix, RevixWeb.ApiV1.ReplyController, replies_per_minute: 5
config :revix, RevixWeb.Plugs.AppTokenAuth, images_per_minute: 5
