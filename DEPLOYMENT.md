# Deployment

Prerequisites: Docker with Compose, an ARM64 host (CI produces ARM64-only images), two S3 buckets (media and database backups), and AWS SES (default) or any SMTP relay for outbound email.

Maps fetch trace GPX files straight from the media bucket, so give it a CORS rule that allows `GET` from your site's origin, for example:

```json
[{ "AllowedOrigins": ["https://revix.example.com"], "AllowedMethods": ["GET"], "AllowedHeaders": ["*"] }]
```

## Docker

Create a `.env` file alongside `docker-compose.yml`:

```dotenv
# App
DOCKER_TAG=latest
REVIX_HOST=revix.example.com
PHX_SERVER=true
REVIX_PORT=4000          # bound to 127.0.0.1 on the host

# Secrets — generate each with the command in the comment
SECRET_KEY_BASE=         # mix phx.gen.secret
CLOAK_KEY=               # elixir -e "IO.puts(32 |> :crypto.strong_rand_bytes() |> Base.encode64())"

# Database
POSTGRES_PASSWORD=       # choose a strong password
POSTGRES_PORT=5433       # host port for the DB container

# AWS (S3 + SES)
AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=
AWS_S3_REGION=
AWS_S3_BUCKET=           # media uploads
AWS_S3_DUMP_BUCKET=      # database backups

# Overpass (optional)
OVERPASS_API_URL=        # Overpass API base, default https://overpass-api.de/api
OVERPASS_API_BEARER_TOKEN= # optional; bearer token, sent only when OVERPASS_API_URL is https

# SMTP (optional — overrides SES for outbound email when SMTP_HOST is set)
#SMTP_HOST=              # relay hostname; presence enables SMTP
#SMTP_PORT=587
#SMTP_USERNAME=
#SMTP_PASSWORD=
#SMTP_SSL=false          # "true" to connect through SSL instead of STARTTLS
#SMTP_TLS=if_available   # never | always | if_available (default: always when SMTP_USERNAME is set)
#SMTP_TLS_VERIFY=true    # "false" to skip relay certificate verification
#SMTP_AUTH=if_available  # never | always | if_available
#SMTP_HOSTNAME=          # FQDN sent in the EHLO greeting (default: auto-detected)
#SMTP_RETRIES=1
#SMTP_STARTUP_CHECK=false # "true" to probe the relay at boot and abort on failure
```

Create a `docker-compose.yml`:

```yaml
services:
  db:
    image: ghcr.io/curt/postgis:18-3.6-alpine
    restart: unless-stopped
    ports:
      - "${POSTGRES_PORT}:5432"
    environment:
      POSTGRES_DB: revix
      POSTGRES_USER: revix
      POSTGRES_PASSWORD: "${POSTGRES_PASSWORD}"
    volumes:
      - pg_data:/var/lib/postgresql/data

  app:
    image: ghcr.io/curt/revix:${DOCKER_TAG}
    restart: unless-stopped
    env_file: .env
    environment:
      DATABASE_URL: "ecto://revix:${POSTGRES_PASSWORD}@db/revix"
    ports:
      - "127.0.0.1:${REVIX_PORT}:4000"
    depends_on:
      - db

volumes:
  pg_data:
```

Then start everything:

```sh
docker compose up -d
```

The container entrypoint waits for Postgres to be ready, runs migrations automatically, then starts the server. Logs: `docker compose logs -f app`.

**Reverse proxy:** the app listens on `127.0.0.1:${REVIX_PORT}`. Point your proxy at that address and forward `X-Forwarded-For` and `X-Forwarded-Proto` headers so Phoenix generates correct URLs and redirects. `TRUSTED_PROXY_IPS` lists the proxy addresses allowed to send them. Unset, the scheme is read from any loopback or private peer, such as a Docker bridge gateway, and client addresses only from `127.0.0.1` and `::1`. Set it to your proxy's address as the app sees it so per-client limits see real clients; doing so also stops other private peers from setting the scheme.

For the **import API**, configure the proxy to reject request bodies over 8 MB (including multipart overhead) and throttle requests to `/api/import/` before buffering their bodies. Set `TRUSTED_PROXY_IPS` as above. The proxy must replace `X-Forwarded-For` with its immediate client's address or append that address as the final value. Keep the application listener private to the proxy. The application allows two concurrent import writes per node and returns `503` with `Retry-After` when both are busy. Each entry accepts up to 64 photo IDs and 64 place IDs.

**Optional vars:** `POOL_SIZE` (default 10), `AWS_REGION` (default `us-east-1`), `ECTO_IPV6=true` for IPv6 database connections. Setting `SMTP_HOST` switches outbound email from SES to SMTP (with `SMTP_PORT`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_SSL`, `SMTP_TLS`, `SMTP_TLS_VERIFY`, `SMTP_AUTH`, `SMTP_HOSTNAME`, `SMTP_RETRIES` as needed); blank values count as unset. The relay's TLS certificate is verified against the system CA store; set `SMTP_TLS_VERIFY=false` for self-signed or internal relays. Set `SMTP_STARTUP_CHECK=true` to probe the relay at boot (handshake + auth, no mail sent) and abort startup if it fails.
