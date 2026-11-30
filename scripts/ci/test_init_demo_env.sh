#!/usr/bin/env bash
# Exercises scripts/ops/init_demo_env.sh (US-AWS-001 AC-4) on a pseudo-terminal (Python `pty`): the .env it writes,
# the input it rejects and that no secret leaves it.
#
#   scripts/ci/test_init_demo_env.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="${INIT_ENV_SCRIPT:-${ROOT}/scripts/ops/init_demo_env.sh}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
APP="${WORK}/app"
KEY=sk-proj-TESTKEY_0123456789-abcdef
SHA=0123456789abcdef0123456789abcdef01234567

# Types each answer when its prompt is on the screen, as a person would, and records the screen. Exits with the script's code.
cat >"${WORK}/type_answers.py" <<'PY'
import os, pty, select, sys, time
script, out, *answers = sys.argv[1:]
prompts = [b"Domain", b"E-mail", b"OpenAI API key"]
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", script])
screen, sent, end = b"", 0, time.time() + 20
while time.time() < end:
    if select.select([fd], [], [], 0.05)[0]:
        try:
            data = os.read(fd, 4096)
        except OSError:
            break
        if not data:
            break
        screen += data
    elif sent < len(prompts) and prompts[sent] in screen:
        os.write(fd, answers[sent].encode() + b"\n")
        sent += 1
else:
    os.kill(pid, 9)
open(out, "wb").write(screen)
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) & 255)
PY

check() { # description, command...
  local d=$1; shift
  if "$@"; then PASS=$((PASS + 1)); echo "ok   - $d"; else FAIL=$((FAIL + 1)); echo "FAIL - $d"; sed 's/^/       /' "${WORK}/out"; fi
}
fresh() {
  rm -rf "$APP"; mkdir -p "${APP}/scripts/ops"
  cp "${ROOT}/docker-compose.yml" "$APP/"; cp "${ROOT}/scripts/ops/validate_env.sh" "${APP}/scripts/ops/"
}
# run <domain> <email> <key> [VAR=value...]: answers the prompts on a terminal; sets rc and ${WORK}/out
run() {
  local answers=("$1" "$2" "$3"); shift 3
  : >"${WORK}/out"
  env -i PATH="$PATH" APP_DIR="$APP" IMAGE_TAG="$SHA" "$@" python3 "${WORK}/type_answers.py" "$SCRIPT" "${WORK}/out" "${answers[@]}"
  rc=$?
}
env_has() { grep -qxE "$1" "${APP}/.env"; }
# Refused by the script itself, for the expected reason (not because the harness broke).
refused() { [[ $rc == 1 ]] && grep -qE "init_demo_env: .*$1" "${WORK}/out"; }
no_env() { [[ ! -e ${APP}/.env && -z $(find "$APP" -name '.env.*') ]]; }
value() { sed -n "s/^$1=//p" "${APP}/.env"; }

# --- Good input
fresh; run demo.example.org ops+demo@example.org "$KEY"
check "valid answers succeed" test "$rc" = 0
check ".env is 0600" test "$(stat -c %a "${APP}/.env")" = 600
check "no temporary file is left" test -z "$(find "$APP" -name '.env.*')"
for expected in ENVIRONMENT=production DEBUG=False TLS_MODE=acme PUBLIC_SCHEME=https DOMAIN=demo.example.org \
  'ACME_EMAIL=ops\+demo@example.org' 'ACME_CA_SERVER=https://acme-staging-v02.api.letsencrypt.org/directory' \
  HSTS_MAX_AGE_SECONDS=300 LANGCHAIN_TRACING_V2=false "IMAGE_TAG=${SHA}" 'IMAGE_REPOSITORY=ghcr.io/sanchochx/autoops' \
  "OPENAI_API_KEY=${KEY}" 'DB_PASSWORD=[0-9a-f]{64}' 'JWT_SECRET=[0-9a-f]{64}'; do
  check ".env has ${expected%%=*}" env_has "$expected"
done
check "the two generated secrets differ" test "$(value DB_PASSWORD)" != "$(value JWT_SECRET)"
check "validate_env.sh accepts it" env -i PATH="$PATH" APP_DIR="$APP" "${ROOT}/scripts/ops/validate_env.sh"
for secret in "$KEY" "$(value DB_PASSWORD)" "$(value JWT_SECRET)"; do
  check "a secret is not shown (${secret:0:4}...)" eval '! grep -qF -- "$secret" "${WORK}/out"'
done
if docker compose version >/dev/null 2>&1; then
  check "docker compose accepts it" env -i PATH="$PATH" HOME="$WORK" docker compose --project-directory "$APP" config -q
  check "every variable Compose requires comes from it" bash -c \
    "! env -i PATH='$PATH' HOME='$WORK' docker compose --project-directory '$APP' config -q 2>&1 | grep -q ."
fi
first="$(value JWT_SECRET)"; cp "${APP}/.env" "${WORK}/copy"

# --- Never overwrites
run other.example.org ops@example.org "$KEY"
check "an existing .env is refused" refused "already exists"
check "an existing .env is left untouched" cmp -s "${APP}/.env" "${WORK}/copy"
fresh; ln -s "${WORK}/elsewhere" "${APP}/.env"; run demo.example.org ops@example.org "$KEY"
check "a dangling .env link is refused and not followed" eval 'refused "already exists" && [[ ! -e ${WORK}/elsewhere ]]'
fresh; run demo.example.org ops@example.org "$KEY"
check "every run generates new secrets" test "$(value JWT_SECRET)" != "$first"

# --- Environment of the caller and trace
fresh; run demo.example.org ops@example.org "$KEY" JWT_SECRET=short TLS_MODE=selfsigned DB_PASSWORD=password
check "variables of the calling shell do not reach it" eval '[[ $rc == 0 ]] && env_has TLS_MODE=acme && env_has "JWT_SECRET=[0-9a-f]{64}"'
fresh; run demo.example.org ops@example.org "$KEY" SHELLOPTS=xtrace
check "an inherited xtrace does not show the key" eval '! grep -qF -- "$KEY" "${WORK}/out"'

# --- Rejected input: nothing is written
for d in "" localhost https://demo.example.org demo.example.org:8443 demo.example.org/x Demo.example.org 203.0.113.10 \
  'demo.example.org # x' 'a$(id).example.org' -demo.example.org; do
  fresh; run "$d" ops@example.org "$KEY"; check "domain rejected: '${d}'" eval 'refused "domain must be" && no_env'
done
for m in "" ops ops@example 'ops@exa mple.org' 'ops"@example.org' 'ops$@example.org'; do
  fresh; run demo.example.org "$m" "$KEY"; check "e-mail rejected: '${m}'" eval 'refused "valid e-mail" && no_env'
done
for k in "" short 'sk-with space-0123456789abcdef' 'sk-$HOME-0123456789abcdefghij' 'sk-"quote"-0123456789abcdef'; do
  fresh; run demo.example.org ops@example.org "$k"; check "key rejected: '${k}'" eval 'refused "OpenAI key" && no_env'
done
for v in IMAGE_TAG=dev IMAGE_TAG=0123456 'IMAGE_REPOSITORY=ghcr.io/Owner/x' 'AI_MODEL_NAME=a b'; do
  fresh; run demo.example.org ops@example.org "$KEY" "$v"; check "rejected: ${v}" eval 'refused "${v%%=*}" && no_env'
done
fresh; printf '#!/bin/sh\nexit 1\n' >"${APP}/scripts/ops/validate_env.sh"; run demo.example.org ops@example.org "$KEY"
check "if validate_env.sh rejects it, .env is removed" eval 'refused "was rejected" && no_env'
fresh; echo | env -i PATH="$PATH" APP_DIR="$APP" IMAGE_TAG="$SHA" bash "$SCRIPT" >"${WORK}/out" 2>&1; rc=$?
check "without a terminal: exit 2 and nothing is written" eval '[[ $rc == 2 ]] && no_env'
fresh; rm "${APP}/docker-compose.yml"; run demo.example.org ops@example.org "$KEY"
check "outside a deployment it is refused" eval 'refused "docker-compose.yml not found" && no_env'

echo "passed=${PASS} failed=${FAIL}"
[[ $FAIL -eq 0 ]]
