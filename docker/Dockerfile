# Node.js comes from the official image (Debian's nodejs package is the
# upstream-EOL 20.x line). bookworm-slim is the variant that still ships
# linux/arm/v7; the binary runs unchanged on the trixie-based Ruby image.
FROM node:22.24.0-bookworm-slim AS node

# Runtime libraries for the prebuilt maplibre-native Node binding
# (vendor/poster_renderer). The binary is built on Ubuntu 24.04 and links
# lib versions Debian doesn't ship (libicu74, libjpeg8) — vendor exactly
# those .so files and load them via LD_LIBRARY_PATH scoped to the renderer.
FROM ubuntu:24.04 AS mbgl_libs
# Only 64-bit targets ship the prebuilt maplibre-native binding (see the armv7
# skip below), so vendor these libs there only. On 32-bit armhf, Ubuntu 24.04's
# 64-bit time_t transition renamed libuv1/libpng16-16 to *t64, which would break
# the install for libraries armv7 never loads anyway — emit an empty /out.
ARG TARGETARCH
RUN if [ "$TARGETARCH" = "amd64" ] || [ "$TARGETARCH" = "arm64" ]; then \
    apt-get update -qq \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    libicu74 libjpeg-turbo8 libuv1 libwebp7 libpng16-16 libxext6 \
    && mkdir /out \
    && cp -a /usr/lib/*/libicu*.so* /usr/lib/*/libjpeg.so.8* /usr/lib/*/libuv.so.1* \
       /usr/lib/*/libwebp.so.7* /usr/lib/*/libsharpyuv.so* /usr/lib/*/libpng16.so.16* \
       /usr/lib/*/libXext.so.6* /out/; \
    else mkdir /out; fi

# Shared by the build and runtime stages so both agree on paths and settings.
FROM ruby:4.0.10-slim AS base

ARG RAILS_ENV=production

ENV APP_PATH=/var/app
ENV BUNDLE_PATH=/usr/local/bundle/gems
ENV RAILS_LOG_TO_STDOUT=true
ENV RAILS_PORT=3000

WORKDIR $APP_PATH

# ---------------------------------------------------------------------------
# build: compilers, -dev headers, npm and git live here and never reach the
# final image. Produces the installed gems and the precompiled assets.
# ---------------------------------------------------------------------------
FROM base AS build

RUN apt-get update -qq \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential \
    git \
    libpq-dev \
    libxml2-dev \
    libxslt-dev \
    libyaml-dev \
    zlib1g-dev \
    libgeos-dev libgeos++-dev \
    cmake \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

# tzf2 ships no prebuilt gem for 32-bit ARM, so armv7 compiles it from
# source; rb-sys' bindgen needs libclang, and rb-sys fetches its Rust
# toolchain with curl.
ARG TARGETARCH
RUN if [ "$TARGETARCH" = "arm" ]; then \
    apt-get update -qq \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libclang-dev curl \
    && rm -rf /var/lib/apt/lists/*; \
    fi

# Dependency manifests go in before the source, so a code change reuses the
# installed gems and node modules from cache.
COPY Gemfile Gemfile.lock .ruby-version ./

# Install production gems only. They live outside $APP_PATH so the runtime
# stage copies them as their own layer, which a code change leaves untouched.
RUN bundle config set --local path "$BUNDLE_PATH" \
    && bundle config set --local without 'development test' \
    && bundle install --jobs 4 --retry 3 \
    && rm -rf "$BUNDLE_PATH"/ruby/*/cache/*.gem \
       "$BUNDLE_PATH"/ruby/*/gems/*/ext/*/.rb-sys "$BUNDLE_PATH"/ruby/*/gems/*/ext/*/target

# Node deps (tailwind plugins like daisyui) are needed by assets:precompile.
# Install them here so the build does not depend on a host-side `npm install`
# having populated node_modules in the build context.
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund && rm -rf ~/.npm

# Poster renderer dependencies — prebuilt maplibre-native binaries exist for
# x64/arm64 only (Node 22 = ABI 127, which the release ships). On
# armv7 the renderer is skipped; server-side poster rendering is unavailable
# there. Installed outside $APP_PATH (and symlinked back below) so the runtime
# stage ships these ~100 MB as their own layer, untouched by code changes.
COPY vendor/poster_renderer/package.json vendor/poster_renderer/package-lock.json /opt/poster_renderer/
RUN if [ "$(uname -m)" = "x86_64" ] || [ "$(uname -m)" = "aarch64" ]; then \
    cd /opt/poster_renderer \
    && npm ci --no-audit --no-fund \
    && rm -rf ~/.npm; \
    fi

COPY . ./

# Precompile assets. npm is build-only (the runtime calls `node` directly),
# so it is dropped here along with its bundled dependencies.
RUN SECRET_KEY_BASE_DUMMY=1 bundle exec rake assets:precompile \
    && rm -rf node_modules tmp/cache \
       /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx

# Ensure tmp directory exists and is writable by any user (for custom uid:gid
# support), and link the poster renderer's node modules back into the app.
RUN mkdir -p tmp/pids tmp/cache tmp/sockets \
    && chmod -R 777 tmp \
    && if [ -d /opt/poster_renderer/node_modules ]; then \
    ln -s /opt/poster_renderer/node_modules vendor/poster_renderer/node_modules; \
    fi

# Stage a pristine copy of public/ for the entrypoint to sync into the
# persistent volume at runtime. Lives under the app dir, not /tmp, so
# tmpfs-mounted /tmp cannot make the sync silently skip.
RUN cp -r public $APP_PATH/public_dist

# ---------------------------------------------------------------------------
# runtime: only what is needed to run Rails, Sidekiq and the poster renderer.
# No compilers, git, curl, npm or -dev packages.
# ---------------------------------------------------------------------------
FROM base AS runtime

# wget is kept for the compose healthcheck; psql/createdb for the entrypoints;
# gosu for the PUID/PGID privilege drop; procps for `pgrep -f sidekiq`, the
# usual healthcheck of a separate Sidekiq container.
RUN apt-get update -qq \
    && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y -qq \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    wget \
    procps \
    postgresql-client \
    libpq5 \
    libxml2 \
    libxslt1.1 \
    libyaml-0-2 \
    libgeos-c1t64 \
    libcurl4t64 \
    tzdata \
    libjemalloc2 \
    ca-certificates \
    librsvg2-bin fonts-dejavu-core fonts-noto-cjk \
    gosu \
    && rm -rf /var/lib/apt/lists/*

# Node runs the poster renderer; npm is only needed at build time.
COPY --from=node /usr/local/bin/node /usr/local/bin/node

# Headless GL stack for the in-container poster renderer (maplibre-native):
# software rendering via Mesa + a virtual X display. No browser involved.
RUN apt-get update -qq \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    libegl1 libgles2 libgbm1 libglx0 libopengl0 libx11-6 xvfb xauth \
    && (apt-get install -y --no-install-recommends mesa-libgallium 2>/dev/null || true) \
    && rm -rf /var/lib/apt/lists/*

COPY --from=mbgl_libs /out /opt/mbgl-libs

# Preload jemalloc from this architecture's multiarch lib dir
# (x86_64-linux-gnu, aarch64-linux-gnu, arm-linux-gnueabihf).
RUN ls /usr/lib/*/libjemalloc.so.2 > /etc/ld.so.preload

# Return freed pages to the OS quickly instead of holding them in the
# allocator, and cap arena count — keeps idle RSS low on small hosts.
ENV MALLOC_CONF="narenas:2,dirty_decay_ms:1000,muzzy_decay_ms:1000"

# Enable YJIT
ENV RUBY_YJIT_ENABLE=1

# Installed gems plus the bundler config. The base image points
# BUNDLE_APP_CONFIG at /usr/local/bundle, so the `bundle config --local`
# settings (path, without) live there, not in .bundle/. A separate layer from
# the app, so a code change does not re-ship the gems.
COPY --from=build /usr/local/bundle /usr/local/bundle

# Poster renderer node modules (symlinked from vendor/poster_renderer)
COPY --from=build /opt/poster_renderer /opt/poster_renderer

# Application and precompiled assets
COPY --from=build $APP_PATH $APP_PATH

# Entrypoint scripts
COPY --chmod=755 ./docker/entrypoint-env-guard.sh ./docker/web-entrypoint.sh \
    ./docker/sidekiq-entrypoint.sh ./docker/cloud-entrypoint.sh /usr/local/bin/

EXPOSE $RAILS_PORT

STOPSIGNAL SIGINT

ENTRYPOINT [ "bundle", "exec" ]
