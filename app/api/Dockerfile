# syntax=docker/dockerfile:1
# API image: dependencies installed in a full Node.js image, then copied into
# a distroless image (no shell, no package manager) that runs as an unprivileged user.
# Base images are pinned by digest: a rebuild always starts from the same layers.

ARG NODE_IMAGE=node:26.15.0-alpine@sha256:86e5f875d14818ce8131f24a3e8936c20694140045b8f03b645e60534852424e
ARG RUNTIME_IMAGE=gcr.io/distroless/nodejs26-debian13:nonroot@sha256:98f3e55809fbef854a14bbcfc7a83e70906ff818643b60ff1c997a1c9ff49ac9

# --- Production dependencies only ---------------------------------------------------------
FROM ${NODE_IMAGE} AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts && npm cache clean --force

# --- Tests (docker build --target test): run by "make app-test" and the pipeline ------------
FROM ${NODE_IMAGE} AS test
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts
COPY . .
RUN npm test

# --- Runtime --------------------------------------------------------------------------------
FROM ${RUNTIME_IMAGE}
ARG APP_VERSION=dev
LABEL org.opencontainers.image.title="logistics-api" \
      org.opencontainers.image.version="${APP_VERSION}"
ENV NODE_ENV=production \
    APP_VERSION=${APP_VERSION} \
    PORT=3000
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY package.json ./
COPY src ./src
COPY migrations ./migrations
COPY seed ./seed
# Numeric user (65532, "nonroot"): Kubernetes can check runAsNonRoot without a lookup.
USER 65532:65532
EXPOSE 3000
# The entrypoint of the image is node: the commands are script paths.
CMD ["src/server.js"]
