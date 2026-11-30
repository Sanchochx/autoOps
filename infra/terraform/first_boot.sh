#!/usr/bin/env bash
# First boot of the ephemeral AWS demo (US-AWS-001 AC-3). Terraform passes it as user data (compute.tf) and cloud-init runs
# it once, as root. It holds no secrets and does not start the stack: .env is created afterwards, by hand.
#
# Variables (exported by the user data header):
#   AUTO_TERMINATE_HOURS   hours until the instance powers off, which terminates it
#   REPOSITORY_URL         public repository to clone
#   IMAGE_TAG              full commit SHA to check out
# Optional: APP_DIR=/opt/autoops  SYSTEMD_DIR=/etc/systemd/system  TERMINATE_BIN=/usr/local/sbin/autoops-terminate
#           RETRY_DELAY=15
set -Eeuo pipefail

APP_DIR="${APP_DIR:-/opt/autoops}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
TERMINATE_BIN="${TERMINATE_BIN:-/usr/local/sbin/autoops-terminate}"
RETRY_DELAY="${RETRY_DELAY:-15}"

log() { echo "first_boot: $*"; }

# --- 1. Automatic termination, before anything that can fail -----------------------------------------------------------
# Without the timer there is no demo: if it cannot be armed, power off now instead of running (and billing) unattended.
trap 'log "ERROR: the termination timer could not be armed, powering off"; systemctl poweroff' ERR

[[ ${AUTO_TERMINATE_HOURS:-} =~ ^([1-9]|1[0-2])$ ]]
max_seconds=$((AUTO_TERMINATE_HOURS * 3600))
deadline=$((EPOCHSECONDS + max_seconds))
deadline_text="$(TZ=UTC printf '%(%Y-%m-%d %H:%M:%S)T UTC' "$deadline")"

# The deadline is absolute, so a reboot does not extend it. It is checked every minute instead of being an OnCalendar=
# date: a Persistent= timer that already fired once does not fire again on the next boot. The uptime limit covers a clock
# that is moved back.
cat >"$TERMINATE_BIN" <<EOF
#!/usr/bin/env bash
read -r uptime _ </proc/uptime
if ((EPOCHSECONDS >= ${deadline} || \${uptime%.*} >= ${max_seconds})); then
  echo "deadline of the demo reached (${deadline_text}): powering off"
  exec systemctl poweroff
fi
EOF
chmod 0755 "$TERMINATE_BIN"

cat >"${SYSTEMD_DIR}/autoops-terminate.service" <<EOF
[Unit]
Description=Power off the AutoOps demo after ${deadline_text} (the instance terminates on shutdown)

[Service]
Type=oneshot
ExecStart=${TERMINATE_BIN}
EOF

cat >"${SYSTEMD_DIR}/autoops-terminate.timer" <<EOF
[Unit]
Description=Check the deadline of the AutoOps demo (${deadline_text}) every minute

[Timer]
OnBootSec=15s
OnUnitActiveSec=60s
AccuracySec=1s

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
# One run of the check proves that it works; before the deadline it does nothing.
systemctl start autoops-terminate.service
systemctl enable --now autoops-terminate.timer
systemctl is-active --quiet autoops-terminate.timer
log "automatic termination armed for ${deadline_text}"

# From here on a failure leaves the host half prepared but still with its deadline.
trap 'log "ERROR: failed at line ${LINENO}; the automatic termination stays armed for ${deadline_text}" >&2' ERR

# apt may be busy or a mirror may fail right after boot. Every retried step is idempotent.
retry() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if "$@"; then return 0; fi
    log "attempt ${attempt} failed: $*" >&2
    sleep "$RETRY_DELAY"
  done
  return 1
}

# --- 2. Packages -------------------------------------------------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
retry apt-get update -qq
# curl, gnupg and jq are required by 60_docker.sh.
retry apt-get install -y -qq -o DPkg::Lock::Timeout=300 ca-certificates curl git gnupg jq

# --- 3. Service user (same identity as 10_users.sh, which cannot run unattended) -----------------------------------------
if ! id autoops >/dev/null 2>&1; then
  groupadd --gid 1500 autoops
  useradd --system --uid 1500 --gid 1500 --home-dir "$APP_DIR" --no-create-home --shell /usr/sbin/nologin autoops
fi

# --- 4. Repository at the commit of the images ---------------------------------------------------------------------------
[[ ${IMAGE_TAG:-} =~ ^[0-9a-f]{40}$ && ${REPOSITORY_URL:-} == https://* ]]
git init -q "$APP_DIR"
retry git -C "$APP_DIR" fetch -q --depth 1 "$REPOSITORY_URL" "$IMAGE_TAG"
git -C "$APP_DIR" checkout -q --detach "$IMAGE_TAG"

# --- 5. Docker -----------------------------------------------------------------------------------------------------------
retry bash "${APP_DIR}/scripts/provision/60_docker.sh"

log "host ready at ${IMAGE_TAG}; next: create .env and start the stack (infra/terraform/README.md)"
