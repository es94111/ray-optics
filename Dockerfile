# syntax=docker/dockerfile:1.29.0@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

# The build stages only produce static files, so they run once on the build
# machine's own architecture. Only the runtime stage is built per platform.

# ---- Dependencies -----------------------------------------------------------
FROM --platform=$BUILDPLATFORM node:26.15.0-bookworm-slim@sha256:4a5807762790d6e489c993634938788d597859e636be4c5219f4f3690119ba2f AS deps
WORKDIR /app

# Native build deps for optional dependencies (canvas, sharp, jsdoc) used by
# the build scripts, plus CJK/Tamil fonts needed to render gallery thumbnails.
RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    libcairo2-dev \
    libjpeg-dev \
    libpango1.0-dev \
    libgif-dev \
    build-essential \
    g++ \
    fonts-noto-cjk \
    fonts-noto-cjk-extra \
    fonts-noto-core \
    fonts-taml \
    fonts-lohit-taml \
    fonts-dejavu \
    && rm -rf /var/lib/apt/lists/*

COPY package.json package-lock.json ./
RUN npm ci

# ---- Gallery images ---------------------------------------------------------
# Rendering takes most of the build time. Copy only the files that affect the
# images, so that other changes reuse this stage from the build cache. A new
# input of buildScenes.mjs, buildImages.mjs or src/core has to be added here.
FROM deps AS images
COPY webpack.node.config.mjs ./
COPY --parents \
    data/galleryScenes \
    data/moduleScenes \
    data/localeRoutes.json \
    locales/*/gallery.json \
    locales/en/simulator.json \
    scripts/buildImages.mjs \
    scripts/buildScenes.mjs \
    src/core \
    ./
RUN npm run build-scenes \
    && npm run build-node \
    && npm run build-images \
    && find dist -type f ! -name '*.avif' ! -name '*.jpg' -delete

# ---- Website ----------------------------------------------------------------
FROM deps AS source
COPY --exclude=.git . .

# buildPages.mjs reads the Git history to generate the contributors list.
# Mount the metadata only for this command so it stays out of image layers.
FROM source AS site
RUN --mount=type=bind,source=.git,target=/app/.git npm run build-site

# ---- GitHub Release files ---------------------------------------------------
FROM source AS release-build
RUN --mount=type=bind,source=.git,target=/app/.git \
    npm run build-site:release && npm run build-integrations:release

# Used by release.yml, which exports this stage to a local directory.
FROM scratch AS release
COPY --from=images /app/dist /website
COPY --from=release-build /app/dist /website
COPY --from=release-build /app/dist-integrations /integrations

# ---- Web server -------------------------------------------------------------
# Install the current versions of the libraries that nginx needs in an empty root
# file system. Vulnerability scanners read its package database, so add the entry
# of nginx, which is copied from the base image and updated by Dependabot.
FROM nginx:1.31.11-alpine@sha256:25a0ee122bb000ec1286aa01f6dd34c8e01fb1a2c730e723398c513093cdc2c8 AS webserver
RUN apk add --no-cache --no-scripts --initdb --root /rootfs \
        --keys-dir /etc/apk/keys --repositories-file /etc/apk/repositories \
        alpine-release \
        libssl3 \
        pcre2 \
        zlib \
    && awk 'BEGIN { RS = ""; ORS = "\n\n" } /(^|\n)P:nginx\n/' /lib/apk/db/installed >> /rootfs/lib/apk/db/installed \
    && install -d -o 65532 -g 65532 /rootfs/run /rootfs/var/cache/nginx

# ---- Runtime stage ----------------------------------------------------------
# No shell, package manager or other tools, and no root user.
FROM scratch AS runtime

COPY --from=webserver /rootfs /
COPY --from=webserver /usr/sbin/nginx /usr/sbin/nginx
COPY --from=webserver /etc/nginx/mime.types /etc/nginx/mime.types
COPY docker/nginx.conf /etc/nginx/nginx.conf
COPY --link --from=images /app/dist /usr/share/nginx/html
COPY --link --from=site /app/dist /usr/share/nginx/html

USER 65532:65532
EXPOSE 80

# SIGQUIT lets nginx finish the open requests. SIGTERM would drop them.
STOPSIGNAL SIGQUIT
ENTRYPOINT ["/usr/sbin/nginx", "-e", "/dev/stderr"]
