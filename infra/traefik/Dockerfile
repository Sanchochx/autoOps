# syntax=docker/dockerfile:1
# Traefik with its configuration baked in (US-PROXY-001). The configuration is immutable and
# independent of host file permissions, and the image can be published to GHCR (Phase 5, CI/CD).
# Build context: infra/traefik. Nothing configurable lives here: DOMAIN and GATEWAY_PORT are
# read from the environment by dynamic/routes.yml at runtime.
ARG TRAEFIK_VERSION=v3.7.17
FROM traefik:${TRAEFIK_VERSION}

# Patch packages until the traefik base (alpine 3.24) ships the fixes:
#   libcrypto3, libssl3 CVE-2026-124709  fixed in 3.5.9-r2
# Remove a package from this line once the `images` Trivy scan stays green without it.
RUN apk upgrade --no-cache libcrypto3 libssl3

COPY traefik.yml /etc/traefik/traefik.yml
COPY dynamic/ /etc/traefik/dynamic/
COPY entrypoint.sh /etc/traefik/entrypoint.sh

# The container runs as an unprivileged UID (set in docker-compose.yml): the files must be
# world-readable whatever the mode they had in the build context.
RUN chmod -R a+rX /etc/traefik

# ACME storage (TLS_MODE=acme): the named volume mounted here inherits this owner on first use, so
# acme.json is writable by the unprivileged proxy and survives container recreation.
RUN mkdir /acme && chown 65532:65532 /acme && chmod 0700 /acme

# Same unprivileged UID that docker-compose.yml sets with `user:`; declared here so the image is safe on its own
# (Trivy DS-0002) and the Compose value stays a no-op.
USER 65532:65532

ENTRYPOINT ["/etc/traefik/entrypoint.sh"]
