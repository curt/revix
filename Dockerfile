ARG MIX_ENV="prod"
# Both stages use this Alpine release: the release's ERTS and NIFs load only
# on the libraries they were built against. hexpm/elixir must publish it.
ARG ALPINE_VERSION="3.24.1"

### Build stage ###

FROM hexpm/elixir:1.19.5-erlang-28.5.0.5-alpine-${ALPINE_VERSION} AS build

RUN apk add --no-cache git gcc g++ musl-dev make cmake postgresql-client nodejs npm

ARG MIX_ENV
ENV MIX_ENV="${MIX_ENV}"

WORKDIR /opt/revix

RUN mix local.hex --force && \
    mix local.rebar --force

COPY VERSION.default VERSION.full
COPY mix.exs mix.lock ./
RUN mix deps.get --only $MIX_ENV

RUN mkdir config
COPY config/config.exs config/$MIX_ENV.exs config/
RUN mix deps.compile

# Bake the current IANA tzdata release into the image so containers don't
# have to download it from the tzdata release server on first boot.
RUN mix run --no-start -e "Application.ensure_all_started(:tzdata); Tzdata.ReleaseUpdater.poll_for_update()"

# Install npm packages early for better caching
COPY assets/package.json assets/package-lock.json ./assets/
RUN cd assets && npm ci --progress=false --no-audit --loglevel=error

COPY priv priv
COPY assets assets
COPY lib lib
COPY .git .git
COPY Makefile VERSION ./
RUN make write-version
RUN mix assets.deploy && \
    mix compile

COPY config/runtime.exs config/
RUN mix phx.gen.release && \
    mix release

### Distribute stage ###

FROM alpine:${ALPINE_VERSION} AS dist

ARG MIX_ENV

RUN apk --no-cache add postgresql-client libstdc++ openssl ncurses-libs imagemagick imagemagick-jpeg imagemagick-heic imagemagick-webp

RUN addgroup -g 1000 revix && \
    adduser -u 1000 -G revix -D -h /opt/revix revix

COPY --from=build --chown=revix:revix /opt/revix/_build/$MIX_ENV/rel/revix /opt/revix
COPY --chown=revix:revix ./docker-entrypoint.sh /opt/revix/docker-entrypoint.sh

USER revix

WORKDIR /opt/revix

EXPOSE 4000

ENTRYPOINT ["./docker-entrypoint.sh"]
