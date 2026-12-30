#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_runtime_check_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026-12-28
# Revision...: v0.1.0
# Purpose....: Tests with stand-ins (no runtime, no lab) for
#              scripts/lab_runtime_check.sh and for the COMPOSE switch: no
#              hard-wired 'docker' command line in common/scripts and Makefile,
#              labctl.sh / provide_jre.sh call the runtime named in COMPOSE.
#              make test calls it. Nothing here proves a real runtime.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SUT="${REPO_DIR}/scripts/lab_runtime_check.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin" "${WORK}/home"
export FAKE_LOG="${WORK}/calls.log"
PASS=0 FAIL=0

check() {
    if [[ "$2" == 0 ]]; then
        PASS=$((PASS + 1))
        echo "ok   $1"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL $1"
        [[ -f "${WORK}/out" ]] && sed -e 's/^/     /' "${WORK}/out" >&2
    fi
}

# stand-in container CLI, name from $0: docker and podman answer like the real ones, the name is logged
cat >"${WORK}/bin/fakecli" <<'FAKE'
#!/usr/bin/env bash
me="${0##*/}"
printf '%s %s\n' "${me}" "$*" >>"${FAKE_LOG}"
case "$1" in
    --version) echo "${me} version 9.9.9" ;;
    context) echo "${FAKE_CONTEXT:-default}" ;;
    info)
        case "$*" in
            *Rootless*) echo "${FAKE_ROOTLESS:-true}" ;;
            *) echo "[name=seccomp,profile=builtin]" ;;
        esac
        ;;
    image) case "$2" in inspect) echo arm64 ;; esac ;;
    compose)
        if [[ "${me}" == podman ]]; then
            # podman 6.2.1 wraps the banner in ANSI underline/reset codes and adds an empty line (measured 2026-12-30)
            printf '\033[4m>>>> Executing external compose provider "/opt/bin/docker-compose". Please see podman-compose(1) for how to disable this message. <<<<\033[24m\n\n' >&2
            printf '\033[0mDocker Compose version v2.40.0\n'
        else
            echo "Docker Compose version v2.40.0"
        fi
        ;;
    inspect)
        case "$*" in
            *State.Status*) echo "${FAKE_STATE:-running}" ;;
            *Mounts*) echo "${FAKE_MOUNT:-bind}" ;;
            *State.Health*) echo "${FAKE_HEALTH:-healthy}" ;;
        esac
        ;;
    exec) echo "${FAKE_OWNER:-54321:54321 oracle}" ;;
esac
FAKE
chmod +x "${WORK}/bin/fakecli"
ln -s fakecli "${WORK}/bin/docker"
ln -s fakecli "${WORK}/bin/podman"
cat >"${WORK}/bin/make" <<'FAKE'
#!/usr/bin/env bash
printf 'make %s\n' "$*" >>"${FAKE_LOG}"
exit "${FAKE_MAKE_RC:-0}"
FAKE
chmod +x "${WORK}/bin/make"

run() { HOME="${WORK}/home" PATH="${WORK}/bin:/usr/bin:/bin" LAB_RUNTIME_OUT="${WORK}/res" "$@"; }
value() { awk -F'\t' -v k="$2" '$1 == k { print substr($0, length(k) + 2) }' "${WORK}/res/$1.kv"; }

# --- collect -------------------------------------------------------------------
: >"${FAKE_LOG}"
run "${SUT}" collect docker >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && "$(value docker version)" == "docker version 9.9.9" && "$(value docker rootless)" == "no (daemon runs as root in the VM)" &&
    "$(value docker image_arch)" == arm64 && "$(value docker bind_owner)" == "54321:54321 oracle (bind)" &&
    "$(value docker health)" == healthy && "$(value docker compose)" == "docker compose: Docker Compose version v2.40.0" ]] && rc=0 || rc=1
check "collect docker: all six facts" "${rc}"

run "${SUT}" collect podman >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && "$(value podman rootless)" == yes && "$(value podman compose)" == "podman compose -> docker-compose: Docker Compose version v2.40.0" ]] && rc=0 || rc=1
check "collect podman: rootless yes, compose provider named" "${rc}"
grep -q '^podman info --format {{.Host.Security.Rootless}}' "${FAKE_LOG}" && rc=0 || rc=1
check "collect podman: asks podman info for Rootless" "${rc}"

FAKE_OWNER="0:0 root" FAKE_MOUNT=volume run "${SUT}" collect podman >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "$(value podman bind_owner)" == "0:0 root (volume) - expected UID 54321 - mount type 'volume', not bind" ]] && rc=0 || rc=1
check "wrong owner and a volume are named, not hidden" "${rc}"

FAKE_STATE=exited run "${SUT}" collect podman >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "$(value podman health)" == SKIP:*"not running"* ]] && rc=0 || rc=1
check "container down: SKIP with reason, no empty cell" "${rc}"

# colima: docker context decides
printf "#!/usr/bin/env bash\necho colima version 0.10.3\n" >"${WORK}/bin/colima"
chmod +x "${WORK}/bin/colima"
FAKE_CONTEXT=desktop-linux run "${SUT}" collect colima >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "$(value colima rootless)" == "SKIP: docker context is 'desktop-linux', not colima"* ]] && rc=0 || rc=1
check "colima column refuses Docker Desktop numbers" "${rc}"
rm -f "${WORK}/bin/colima"

# runtime not installed (colima has no stand-in)
run "${SUT}" collect colima >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && "$(value colima version)" == "SKIP: colima not installed" ]] && rc=0 || rc=1
check "colima not installed: SKIP, exit 0" "${rc}"

# --- report --------------------------------------------------------------------
run "${SUT}" report >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && "$(sed -n 1p "${WORK}/out")" == "| Item | docker | podman | colima |" ]] &&
    grep -q '^| First creation (make up, empty data) | not measured | not measured | not measured |$' "${WORK}/out" && rc=0 || rc=1
check "report: Markdown table, unmeasured times named" "${rc}"

# --- time ----------------------------------------------------------------------
mkdir -p "${WORK}/home/oradba-labs-data/base19/db19/oradata"
run "${SUT}" time podman create --yes >"${WORK}/out" 2>&1 && rc=0 && rc=1 || rc=0
check "time create refuses a non-empty data directory" "${rc}"
rm -rf "${WORK}/home/oradba-labs-data"

: >"${FAKE_LOG}"
run "${SUT}" time podman create --dry-run >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && ! -s "${FAKE_LOG}" ]] && rc=0 || rc=1
check "time --dry-run: plan only, no make" "${rc}"

run "${SUT}" time podman create >"${WORK}/out" 2>&1 && rc=1 || rc=$?
[[ "${rc}" == 2 && ! -s "${FAKE_LOG}" ]] && rc=0 || rc=1
check "time without --yes: exit 2, no make" "${rc}"

MAKE="${WORK}/bin/make" run "${SUT}" time podman create --yes >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && "$(value podman create_s)" =~ ^[0-9]+$ ]] && grep -q '^make -C .* up LAB=base19 COMPOSE=podman$' "${FAKE_LOG}" && rc=0 || rc=1
check "time create --yes: make up COMPOSE=podman, seconds stored" "${rc}"

MAKE="${WORK}/bin/make" FAKE_MAKE_RC=3 run "${SUT}" time podman create --yes >"${WORK}/out" 2>&1 && rc=1 || rc=0
[[ "$(value podman create_s)" == "FAIL: make up exit 3 after "* ]] && rc=0 || rc=1
check "failed make up is recorded as FAIL, exit != 0" "${rc}"

# --- usage ---------------------------------------------------------------------
run "${SUT}" --gibts-nicht >"${WORK}/out" 2>&1 && rc=1 || rc=$?
[[ "${rc}" == 2 ]] && rc=0 || rc=1
check "unknown option: exit 2" "${rc}"
run "${SUT}" collect lxc >"${WORK}/out" 2>&1 && rc=1 || rc=$?
[[ "${rc}" == 2 ]] && rc=0 || rc=1
check "unknown runtime: exit 2" "${rc}"

# --- COMPOSE switch ------------------------------------------------------------
# static: no 'docker <subcommand>' on a command line (comments and strings excluded by the pattern below)
# shellcheck disable=SC2016
hits=$(grep -nE '(^|[ $(|;&"])docker (exec|inspect|ps|compose|cp|create|rm|pull|image|run|logs|port|stats|volume|network)\b' \
    "${REPO_DIR}"/common/scripts/*.sh "${REPO_DIR}/Makefile" |
    grep -vE '^[^:]+:[0-9]+:[[:space:]]*(#|@echo)' || true)
# allowed: the usage text of the Makefile (@echo) and docker-named messages in the other scripts' comments are filtered above
if [[ -z "${hits}" ]]; then rc=0; else rc=1; echo "${hits}" >"${WORK}/out"; fi
check "no hard-wired docker command in common/scripts and Makefile" "${rc}"

# dynamic: labctl.sh with COMPOSE=podman never calls docker (the docker stand-in logs, the log must stay podman only)
mkdir -p "${WORK}/home/oradba-labs-data/seclab/db26/oradata"
: >"${WORK}/home/oradba-labs-data/seclab/db26/oradata/.TEST.created"
: >"${FAKE_LOG}"
HOME="${WORK}/home" PATH="${WORK}/bin:/usr/bin:/bin" COMPOSE=podman FAKE_STATE=true "${REPO_DIR}/common/scripts/labctl.sh" fra seclab >"${WORK}/out" 2>&1 || true
[[ -s "${FAKE_LOG}" ]] && ! grep -q '^docker ' "${FAKE_LOG}" && grep -q '^podman ' "${FAKE_LOG}" && rc=0 || rc=1
check "labctl.sh COMPOSE=podman: only podman is called" "${rc}"

# provide_jre.sh --dry-run asks the runtime named in COMPOSE
: >"${FAKE_LOG}"
HOME="${WORK}/home" PATH="${WORK}/bin:/usr/bin:/bin" COMPOSE=podman "${REPO_DIR}/common/scripts/provide_jre.sh" --dry-run base19-db19 >"${WORK}/out" 2>&1 || true
[[ -s "${FAKE_LOG}" ]] && ! grep -q '^docker ' "${FAKE_LOG}" && grep -q '^podman ' "${FAKE_LOG}" && rc=0 || rc=1
check "provide_jre.sh COMPOSE=podman: only podman is called" "${rc}"

echo "${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" == 0 ]]
