#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: labctl_copy_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.28
# Revision...: v0.1.0
# Purpose....: Test 'labctl.sh golden' and the copy reset (LAB_RESET=copy, tde26) with
#              a stand-in for docker: order of stop / one-off container / start,
#              the refusals (keystore configured, unclean stop, no copy, no
#              terminal), the flags of the one-off container. No database; what
#              the real containers do is only shown by the lab run. make test
#              calls it. Runs in a copy of the repo tree - no lab.env in the repo.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
TREE="${WORK}/repo"
mkdir -p "${TREE}/common/scripts" "${TREE}/labs/tde26" "${WORK}/bin" "${WORK}/home"
cp "${REPO_DIR}/common/scripts/labctl.sh" "${TREE}/common/scripts/"
cp "${REPO_DIR}/VERSION" "${TREE}/"
cp "${REPO_DIR}/labs/tde26/compose.yml" "${REPO_DIR}/labs/tde26/lab.env.example" "${TREE}/labs/tde26/"
printf '#!/usr/bin/env bash\nexit 0\n' >"${TREE}/labs/tde26/verify.sh"
chmod +x "${TREE}/labs/tde26/verify.sh"
readonly SUT="${TREE}/common/scripts/labctl.sh"
DATA="${WORK}/home/oradba-labs-data/tde26"
mkdir -p "${DATA}/db26/oradata"
: >"${DATA}/db26/oradata/.FREE.created"
export FAKE_LOG="${WORK}/docker.log" FAKE_STATE="${WORK}/state"
PASS=0 FAIL=0

# stand-in docker: state file "<status> <exit code>"; stop writes "exited $FAKE_STOP_CODE", up writes "running 0"
cat >"${WORK}/bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_LOG}"
case "$1" in
    inspect)
        case "$*" in
            *"State.Health"*) echo healthy ;;
            *"State.ExitCode"*) cat "${FAKE_STATE}" ;;
            *"State.Status"*) read -r st _ <"${FAKE_STATE}" && echo "${st}" ;;
            *) ;;
        esac
        ;;
    exec)
        case "$*" in
            *pgrep*) exit 1 ;;
            *) cat >/dev/null; echo "${FAKE_WALLET:-}" ;;
        esac
        ;;
    ps) echo "tde26-db26 db26" ;;
    compose)
        case " $* " in
            *" config --services"*) echo db26 ;;
            *" stop "*) echo "exited ${FAKE_STOP_CODE:-0}" >"${FAKE_STATE}" ;;
            *" up "*) echo "running 0" >"${FAKE_STATE}" ;;
        esac
        ;;
esac
FAKE
chmod +x "${WORK}/bin/docker"

check() {
    if [[ "$2" == 0 ]]; then
        PASS=$((PASS + 1))
        echo "ok   $1"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL $1"
        sed -e 's/^/     /' "${WORK}/out" >&2
        sed -e 's/^/     docker: /' "${FAKE_LOG}" >&2
    fi
}
# run <state> args... : stdin is /dev/null (no terminal)
run() {
    echo "$1" >"${FAKE_STATE}"
    shift
    : >"${FAKE_LOG}"
    HOME="${WORK}/home" PATH="${WORK}/bin:${PATH}" "${SUT}" "$@" >"${WORK}/out" 2>&1 </dev/null && rc=0 || rc=$?
}
logged() { grep -qE -- "$1" "${FAKE_LOG}"; }
not_logged() { ! logged "$1"; }
b2i() { if "$@"; then echo 0; else echo 1; fi; }

# --- golden
run "running 0" golden tde26 --dry-run
check "golden --dry-run: no stop, no one-off container" "$(b2i not_logged ' (stop|run) ')"

FAKE_WALLET="/opt/oracle/dbconfig/FREE/wallet" run "running 0" golden tde26
check "golden refuses a database with WALLET_ROOT (the demo has run), stops nothing" \
    "$([[ ${rc} == 1 ]] && grep -q 'WALLET_ROOT is set' "${WORK}/out" && not_logged ' stop ' && echo 0 || echo 1)"

FAKE_STOP_CODE=137 run "running 0" golden tde26
check "golden refuses a container that did not stop with exit 0, copies nothing" \
    "$([[ ${rc} == 1 ]] && grep -q "expected 'exited 0'" "${WORK}/out" && not_logged ' run ' && echo 0 || echo 1)"

run "running 0" golden tde26
check "golden: stop, one-off container save as root with the copy mount, start" \
    "$([[ ${rc} == 0 ]] && logged ' stop db26' && logged "run --rm --no-deps -T --user root -v ${DATA}/golden/db26:/opt/oracle/golden --entrypoint bash db26 /opt/oracle/common/scripts/lab_copy.sh save" && logged ' up -d' && echo 0 || echo 1)"
order=$(grep -oE " stop db26$|lab_copy.sh (save|restore)$| up -d$" "${FAKE_LOG}" | tr -d " "  | tr "\n" ",")
check "golden: order stop, save, up" "$([[ "${order}" == "stopdb26,lab_copy.shsave,up-d," ]] && echo 0 || echo 1)"

run "running 0" golden seclab
check "golden on a lab without compose file is refused" "$([[ ${rc} == 1 ]] && echo 0 || echo 1)"

# --- reset
run "running 0" reset tde26 --yes
check "reset without a saved copy is refused, stops nothing" \
    "$([[ ${rc} == 1 ]] && grep -q 'no saved copy' "${WORK}/out" && not_logged ' stop ' && echo 0 || echo 1)"

mkdir -p "${DATA}/golden/db26"
echo date=x >"${DATA}/golden/db26/MANIFEST"

run "running 0" reset tde26
check "reset without --yes and without a terminal is refused, stops nothing" \
    "$([[ ${rc} == 1 ]] && grep -q 'no terminal' "${WORK}/out" && not_logged ' stop ' && echo 0 || echo 1)"

run "running 0" reset tde26 --dry-run
check "reset --dry-run: no stop, no restore" "$(b2i not_logged ' (stop|run) ')"

FAKE_STOP_CODE=1 run "running 0" reset tde26 --yes
check "reset aborts before the restore when the stop is not clean" \
    "$([[ ${rc} == 1 ]] && grep -q 'reset aborted, nothing changed' "${WORK}/out" && not_logged 'lab_copy.sh restore' && echo 0 || echo 1)"

run "running 0" reset tde26 --yes
order=$(grep -oE " stop db26$|lab_copy.sh (save|restore)$| up -d$" "${FAKE_LOG}" | tr -d " "  | tr "\n" ",")
check "reset --yes: order stop, restore, up (was running)" "$([[ ${rc} == 0 && "${order}" == "stopdb26,lab_copy.shrestore,up-d," ]] && echo 0 || echo 1)"

run "exited 0" reset tde26 --yes
check "reset of a stopped lab restores and does not start it" \
    "$([[ ${rc} == 0 ]] && logged 'lab_copy.sh restore' && not_logged ' up -d' && grep -q 'make up LAB=tde26' "${WORK}/out" && echo 0 || echo 1)"

run "running 0" fra tde26
check "fra on a copy-reset lab does nothing" "$([[ ${rc} == 0 ]] && grep -q 'no recovery area handling' "${WORK}/out" && not_logged 'lab_fra.sh' && echo 0 || echo 1)"

echo "${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" == 0 ]]
