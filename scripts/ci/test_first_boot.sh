#!/usr/bin/env bash
# Exercises infra/terraform/first_boot.sh (US-AWS-001 AC-3) with fake system commands: the automatic termination comes
# before anything that can fail, a host without it powers off, and a later failure leaves it armed.
#
#   scripts/ci/test_first_boot.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="${FIRST_BOOT_SCRIPT:-${ROOT}/infra/terraform/first_boot.sh}"
SHA=0123456789abcdef0123456789abcdef01234567
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
mkdir -p "${WORK}/bin"

# Every fake logs its call; FAIL_ON is an extended regex of calls that must fail.
cat >"${WORK}/bin/fake" <<'FAKE'
#!/usr/bin/env bash
call="$(basename "$0") $*"
echo "$call" >>"$CALLS"
[[ -z ${FAIL_ON:-} || ! $call =~ $FAIL_ON ]] || exit 1
case $call in
  "id autoops") exit 1 ;; # the user does not exist yet
  "git -C "*" checkout "*)
    mkdir -p "${APP_DIR}/scripts/provision"
    printf '#!/usr/bin/env bash\necho 60_docker >>"$CALLS"\n' >"${APP_DIR}/scripts/provision/60_docker.sh" ;;
esac
exit 0
FAKE
chmod +x "${WORK}/bin/fake"
for c in systemctl apt-get git id groupadd useradd sleep; do ln -s fake "${WORK}/bin/${c}"; done

check() { # description, command...
  local d=$1; shift
  if "$@"; then PASS=$((PASS + 1)); echo "ok   - $d"; else FAIL=$((FAIL + 1)); echo "FAIL - $d"; fi
}
run() { # VAR=value...: one run on a clean host; sets rc
  rm -rf "${WORK}/host"; mkdir -p "${WORK}/host/systemd"; : >"${WORK}/calls"
  env PATH="${WORK}/bin:${PATH}" CALLS="${WORK}/calls" APP_DIR="${WORK}/host/app" SYSTEMD_DIR="${WORK}/host/systemd" \
    TERMINATE_BIN="${WORK}/host/terminate" RETRY_DELAY=0 AUTO_TERMINATE_HOURS=4 \
    REPOSITORY_URL=https://example.com/x.git IMAGE_TAG="$SHA" "$@" bash "$SCRIPT" >"${WORK}/out" 2>&1
  rc=$?
}
called() { grep -qE "$1" "${WORK}/calls"; }
not_called() { ! called "$1"; }
line_of() { grep -nE -m1 "$1" "${WORK}/calls" | cut -d: -f1; }
armed() { called '^systemctl enable --now autoops-terminate.timer$' && [[ -x ${WORK}/host/terminate ]]; }
powered_off() { called '^systemctl poweroff$'; }
terminate_calls() { # <uptime limit and deadline are in the generated file>: runs it, says whether it powers off
  : >"${WORK}/calls"
  env PATH="${WORK}/bin:${PATH}" CALLS="${WORK}/calls" bash "$1" >/dev/null 2>&1
  called '^systemctl poweroff$'
}

# --- Normal run
before=$EPOCHSECONDS; run; after=$EPOCHSECONDS
check "a normal run succeeds" test "$rc" = 0
check "the termination is armed" armed
check "the first call is about systemd (nothing that can fail comes before)" bash -c "head -n1 '${WORK}/calls' | grep -q '^systemctl daemon-reload$'"
check "the check is run once before relying on it" called '^systemctl start autoops-terminate.service$'
check "the timer is armed before the first apt-get" test "$(line_of '^systemctl is-active --quiet autoops-terminate.timer')" -lt "$(line_of '^apt-get')"
check "a normal run does not power off" not_called '^systemctl poweroff$'
check "the timer repeats every minute" grep -qx 'OnUnitActiveSec=60s' "${WORK}/host/systemd/autoops-terminate.timer"
check "the timer starts at boot" grep -qx 'WantedBy=timers.target' "${WORK}/host/systemd/autoops-terminate.timer"
check "the service runs the generated check" grep -qx "ExecStart=${WORK}/host/terminate" "${WORK}/host/systemd/autoops-terminate.service"
check "the repository is fetched at the commit" called "^git -C ${WORK}/host/app fetch .* ${SHA}$"
check "Docker is installed with 60_docker.sh" called '^60_docker$'
check "the stack is not started" not_called 'docker compose|compose up'

# --- The generated check
deadline="$(grep -oE 'EPOCHSECONDS >= [0-9]+' "${WORK}/host/terminate" | grep -oE '[0-9]+$')"
check "the deadline is 4 hours away" test "$deadline" -ge $((before + 14400)) -a "$deadline" -le $((after + 14400))
check "the uptime limit is 4 hours" grep -qF '${uptime%.*} >= 14400' "${WORK}/host/terminate"
sed -E "s/(uptime%\.\*\} >= )[0-9]+/\199999999999/" "${WORK}/host/terminate" >"${WORK}/t"
check "before the deadline it does nothing" eval '! terminate_calls "${WORK}/t"'
sed -E "s/EPOCHSECONDS >= [0-9]+/EPOCHSECONDS >= $((EPOCHSECONDS - 1))/; s/(uptime%\.\*\} >= )[0-9]+/\199999999999/" "${WORK}/host/terminate" >"${WORK}/t"
check "after the deadline it powers off" terminate_calls "${WORK}/t"
sed -E "s/(uptime%\.\*\} >= )[0-9]+/\10/" "${WORK}/host/terminate" >"${WORK}/t"
check "with the clock moved back, the uptime limit powers off" terminate_calls "${WORK}/t"

# --- It cannot be armed: power off, and go no further
for case in "AUTO_TERMINATE_HOURS=" "AUTO_TERMINATE_HOURS=0" "AUTO_TERMINATE_HOURS=13" "AUTO_TERMINATE_HOURS=4h" \
  "FAIL_ON=^systemctl daemon-reload" "FAIL_ON=^systemctl start autoops-terminate" "FAIL_ON=^systemctl enable" \
  "FAIL_ON=^systemctl is-active" "SYSTEMD_DIR=${WORK}/missing" "TERMINATE_BIN=${WORK}/missing/x"; do
  run "$case"
  check "not armed (${case#"${WORK}"}): fails, powers off and installs nothing" eval '[[ $rc != 0 ]] && powered_off && not_called "^(apt-get|git)"'
done

# --- A later failure: still armed, no power off
for case in "FAIL_ON=^apt-get update" "FAIL_ON=^apt-get install" "FAIL_ON=^useradd" "FAIL_ON=^git .* fetch" \
  "FAIL_ON=^git .* checkout" "IMAGE_TAG=latest" "IMAGE_TAG=" "REPOSITORY_URL="; do
  run "$case"
  check "later failure (${case}): fails but stays armed" eval '[[ $rc != 0 ]] && armed && ! powered_off && grep -q "stays armed" "${WORK}/out"'
done
run "FAIL_ON=^apt-get update"
check "a failing step is retried 5 times" test "$(grep -c '^apt-get update' "${WORK}/calls")" = 5

echo "passed: ${PASS}, failed: ${FAIL}"
((FAIL == 0))
