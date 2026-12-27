#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: labctl_fra_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.27
# Revision...: v0.1.0
# Purpose....: Test 'labctl.sh fra' with a stand-in for docker (no container):
#              the command lines of the online and the offline path. docker
#              exec has no -T (only docker compose run/exec has) - this test
#              holds the flags. make test calls it.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SUT="${REPO_DIR}/common/scripts/labctl.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin" "${WORK}/home/oradba-labs-data/seclab/db26/oradata"
: >"${WORK}/home/oradba-labs-data/seclab/db26/oradata/.TEST.created"
export FAKE_DOCKER_LOG="${WORK}/docker.log"
PASS=0 FAIL=0

# stand-in docker: logs the arguments; inspect answers FAKE_RUNNING, compose config lists db26
cat >"${WORK}/bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_DOCKER_LOG}"
case "$1" in
    inspect) echo "${FAKE_RUNNING:-false}" ;;
    exec) case " $* " in *" -T "*) echo "unknown shorthand flag: 'T' in -T" >&2; exit 125 ;; esac ;;
    compose) case " $* " in *" config --services"*) echo db26 ;; esac ;;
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
    fi
}

# online path (container running): docker exec, no -T; the stand-in docker would exit 125 on -T
: >"${FAKE_DOCKER_LOG}"
HOME="${WORK}/home" PATH="${WORK}/bin:${PATH}" FAKE_RUNNING=true "${SUT}" fra seclab >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 ]] && grep -q '^exec -i seclab-db26 bash /opt/oracle/common/scripts/lab_fra.sh ' "${FAKE_DOCKER_LOG}" &&
    ! grep -q 'failed' "${WORK}/out" && rc=0 || rc=1
check "online: docker exec -i lab_fra.sh, no -T, no WARN" "${rc}"

# offline path (container down): one-off container via compose run
: >"${FAKE_DOCKER_LOG}"
HOME="${WORK}/home" PATH="${WORK}/bin:${PATH}" FAKE_RUNNING=false "${SUT}" fra seclab >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 ]] && grep -qE ' run --rm --no-deps -T --entrypoint bash db26 /opt/oracle/common/scripts/lab_fra.sh --offline ' \
    "${FAKE_DOCKER_LOG}" && rc=0 || rc=1
check "offline: compose run --rm --no-deps -T ... lab_fra.sh --offline" "${rc}"

echo "${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" == 0 ]]
