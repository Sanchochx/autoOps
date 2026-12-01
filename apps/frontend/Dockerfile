# syntax=docker/dockerfile:1
# Frontend (React + Vite). Built with Node and served as static files by
# unprivileged Nginx. Build context: apps/frontend.
#   docker build -t autoops-frontend \
#     --build-arg VITE_API_BASE_URL=http://localhost:8000 \
#     --build-arg VITE_WS_BASE_URL=ws://localhost:8000/ws \
#     apps/frontend

# ── Stage 1: build ──────────────────────────────────────────────
# Keep in step with apps/frontend/.nvmrc (the Node CI tests with); the `images` job fails on drift.
ARG NODE_VERSION=22
FROM node:${NODE_VERSION}-alpine AS builder

WORKDIR /app

# Vite embeds the VITE_* variables in the bundle at build time (they are public: no secrets).
ARG VITE_API_BASE_URL
ARG VITE_WS_BASE_URL
ARG VITE_TICKETS_POLL_INTERVAL_MS
ENV VITE_API_BASE_URL=$VITE_API_BASE_URL \
    VITE_WS_BASE_URL=$VITE_WS_BASE_URL \
    VITE_TICKETS_POLL_INTERVAL_MS=$VITE_TICKETS_POLL_INTERVAL_MS

# Manifests only: the dependency layer stays cached as long as they do not change.
COPY package.json package-lock.json ./
RUN npm ci

COPY . .
RUN npm run build

# ── Stage 2: runtime ────────────────────────────────────────────
FROM nginx:alpine AS runtime

# Patch packages until the nginx:alpine base (alpine 3.24) ships the fixes:
#   libxslt CVE-2026-87636, CVE-2026-9947                                          fixed in 1.1.43-r4
#   libxml2 CVE-2026-86138, CVE-2026-86139, CVE-2026-86140, CVE-2026-86142,
#           CVE-2026-86143 (fixed in 2.13.9-r4) and CVE-2026-11979                 fixed in 2.13.9-r5
#   libcrypto3, libssl3 CVE-2026-124709                                            fixed in 3.5.9-r2
# Remove a package from this line once the `images` Trivy scan stays green without it.
RUN apk upgrade --no-cache libxslt libxml2 libcrypto3 libssl3

# Full Nginx configuration (replaces the default one, which requires root).
# --chmod: COPY keeps the source mode, and the unprivileged `nginx` user must be able to read it
# whatever the umask of the machine that builds the image.
COPY --chmod=0644 nginx.conf /etc/nginx/nginx.conf
COPY --from=builder /app/dist /usr/share/nginx/html

# Writes only to /tmp (pid and temp files, see nginx.conf); the content is read-only.
USER nginx

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/"]

CMD ["nginx", "-g", "daemon off;"]
