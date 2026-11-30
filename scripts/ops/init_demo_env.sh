#!/usr/bin/env bash
# Creates the .env of the ephemeral AWS demo (US-AWS-001 AC-4) on the instance itself, so no secret goes through Git, Terraform
# or its state. Run it once, from an interactive terminal:
#
#   sudo /opt/autoops/scripts/ops/init_demo_env.sh
#
# It asks for the domain, the Let's Encrypt e-mail and the OpenAI key (no echo) and generates DB_PASSWORD and JWT_SECRET.
# Secrets are never arguments, output or shell history. An existing .env is never overwritten. Certificates come from the
# Let's Encrypt STAGING server until ACME_CA_SERVER is emptied (see infra/terraform/README.md).
#
# Variables (optional):
#   APP_DIR=<repo root>                              deployment directory
#   IMAGE_REPOSITORY=ghcr.io/sanchochx/autoops       where the images are published
#   IMAGE_TAG=<commit checked out in APP_DIR>        full commit SHA
#   AI_MODEL_NAME=gpt-4o-mini
set -euo pipefail
set +x # never trace: the secrets live in shell variables

APP_DIR="${APP_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
IMAGE_REPOSITORY="${IMAGE_REPOSITORY:-ghcr.io/sanchochx/autoops}"
AI_MODEL_NAME="${AI_MODEL_NAME:-gpt-4o-mini}"
ENV_FILE="${APP_DIR}/.env"

die() { echo "init_demo_env: $*" >&2; exit 1; }

[[ -t 0 && -t 1 ]] || { echo "init_demo_env: run this from an interactive terminal (values are prompted)." >&2; exit 2; }
[[ -f ${APP_DIR}/docker-compose.yml ]] || die "docker-compose.yml not found in ${APP_DIR}."
[[ -w $APP_DIR ]] || die "${APP_DIR} is not writable: run it with sudo."
[[ ! -e $ENV_FILE && ! -L $ENV_FILE ]] || die "${ENV_FILE} already exists; it is never overwritten."
command -v openssl >/dev/null || die "openssl is not installed."

IMAGE_TAG="${IMAGE_TAG:-$(git -C "$APP_DIR" rev-parse HEAD)}"
[[ $IMAGE_TAG =~ ^[0-9a-f]{40}$ ]] || die "IMAGE_TAG must be a full commit SHA."
[[ $IMAGE_REPOSITORY =~ ^[a-z0-9./_-]+$ ]] || die "IMAGE_REPOSITORY is not valid (lowercase, no tag)."
[[ $AI_MODEL_NAME =~ ^[A-Za-z0-9._:/-]+$ ]] || die "AI_MODEL_NAME is not valid."

# The accepted characters keep every value literal in .env: no quotes, spaces, `#` or `$` that Compose would interpret.
read -r -p "Domain (e.g. name.duckdns.org): " domain
[[ $domain =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$ ]] || die "the domain must be a lowercase host name with no scheme, port or path."
read -r -p "E-mail for Let's Encrypt: " acme_email
[[ $acme_email =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "that is not a valid e-mail address."
read -r -s -p "OpenAI API key (not shown): " openai_key
echo
[[ $openai_key =~ ^[A-Za-z0-9_-]{20,}$ ]] || die "the OpenAI key is empty, too short or has unexpected characters."

# Hexadecimal: DB_PASSWORD is embedded in DATABASE_URL without escaping.
db_password="$(openssl rand -hex 32)"
jwt_secret="$(openssl rand -hex 32)"

umask 077
tmp="$(mktemp "${APP_DIR}/.env.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
cat >"$tmp" <<EOF
# Created by scripts/ops/init_demo_env.sh. Secrets: never copy this file out of the host.
ENVIRONMENT=production
DEBUG=False
PORT=8000
DB_NAME=autoops_db
DB_USER=autoops_user
DB_PASSWORD=${db_password}
JWT_SECRET=${jwt_secret}
AI_MODEL_NAME=${AI_MODEL_NAME}
OPENAI_API_KEY=${openai_key}
OPENAI_BASE_URL=
LANGCHAIN_TRACING_V2=false
MCP_LOGS_PORT=5001
DOMAIN=${domain}
PUBLIC_SCHEME=https
TLS_MODE=acme
ACME_EMAIL=${acme_email}
ACME_CA_SERVER=https://acme-staging-v02.api.letsencrypt.org/directory
HSTS_MAX_AGE_SECONDS=300
IMAGE_REPOSITORY=${IMAGE_REPOSITORY}
IMAGE_TAG=${IMAGE_TAG}
EOF

# `ln` fails if .env appeared meanwhile: created complete or not at all, never replaced.
ln "$tmp" "$ENV_FILE" || die "${ENV_FILE} already exists; it is never overwritten."

# Only .env counts: a variable of the calling shell would take precedence in validate_env.sh.
if ! env -i PATH="$PATH" APP_DIR="$APP_DIR" "${APP_DIR}/scripts/ops/validate_env.sh"; then
  rm -f "$ENV_FILE"
  die "the configuration was rejected; ${ENV_FILE} was removed."
fi
echo "init_demo_env: ${ENV_FILE} created (0600) for https://${domain} at ${IMAGE_TAG}, with STAGING certificates."
