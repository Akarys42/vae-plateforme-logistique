# syntax=docker/dockerfile:1
# Front image: the React application is built with Node.js, then only the
# static files are served by NGINX running as an unprivileged user on port 8080.

ARG NODE_IMAGE=node:26.15.0-alpine@sha256:86e5f875d14818ce8131f24a3e8936c20694140045b8f03b645e60534852424e
ARG RUNTIME_IMAGE=nginxinc/nginx-unprivileged:1.31.7-alpine-slim@sha256:a8cb0f33d51fa107c96fd2bd3a71aaf564ec131e9d2bdf8700944f0ed8b170d7

FROM ${NODE_IMAGE} AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts
COPY . .
ARG APP_VERSION=dev
RUN VITE_APP_VERSION=${APP_VERSION} npm run build

FROM ${RUNTIME_IMAGE}
ARG APP_VERSION=dev
LABEL org.opencontainers.image.title="logistics-front" \
      org.opencontainers.image.version="${APP_VERSION}"
# Security fixes of the Alpine packages published since the base image was built
# (Trivy blocks critical vulnerabilities).
USER root
RUN apk upgrade --no-cache
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html
# User "nginx" of the base image, numeric for runAsNonRoot.
USER 101:101
EXPOSE 8080
