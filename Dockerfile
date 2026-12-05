# syntax=docker/dockerfile:1.29.0@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

# ---- Build stage ----------------------------------------------------------
FROM node:26.14.0-bookworm-slim@sha256:c54438ba7af5c051f986abcbd084d07111a0c442343f3c27941806a4dddcb57c AS build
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

# buildPages.mjs reads the Git history to generate the contributors list.
# Mount the metadata only for this command so it stays out of image layers.
COPY --exclude=.git . .
RUN --mount=type=bind,source=.git,target=/app/.git npm run build

# ---- Runtime stage ----------------------------------------------------------
FROM nginx:1.31.10-alpine@sha256:7fc0fb4af7bf006aeb31aea88069976060f8f0a0a86b667126742cc17f4e31ae AS runtime

# Pull in Alpine security updates released after the base image was built.
RUN apk update && apk upgrade --no-cache

COPY docker/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html

EXPOSE 80
