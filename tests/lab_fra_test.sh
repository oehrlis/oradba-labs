#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_fra_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.27
# Revision...: v0.1.0
# Purpose....: Test common/scripts/lab_fra.sh with stand-ins for sqlplus and
#              rman (no database, no container). make test calls it.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SUT="${REPO_DIR}/common/scripts/lab_fra.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/home/bin"
export ORACLE_HOME="${WORK}/home" ORACLE_SID="TESTSID"
export FAKE_SQL="${WORK}/sql.log" FAKE_RMAN="${WORK}/rman.log"
PASS=0 FAIL=0

# stand-in sqlplus: logs stdin; answers the used-MB and parameter queries, lists two archived logs
cat >"${WORK}/home/bin/sqlplus" <<'FAKE'
#!/usr/bin/env bash
in=$(cat)
printf '%s\n----\n' "${in}" >>"${FAKE_SQL}"
case "${in}" in
    *"v\$archived_log"*) printf "DELETE NOPROMPT ARCHIVELOG '/fra/a1.arc';\nDELETE NOPROMPT ARCHIVELOG '/fra/a2.arc';\n" ;;
    *"space_used"*) echo "${FAKE_USED_MB:-100}" ;;
    *"db_recovery_file_dest'"*) echo "${FAKE_DEST:-}" ;;
esac
FAKE
cat >"${WORK}/home/bin/rman" <<'FAKE'
#!/usr/bin/env bash
cat >>"${FAKE_RMAN}"
FAKE
chmod +x "${WORK}/home/bin/sqlplus" "${WORK}/home/bin/rman"

check() {
    local name="$1" rc="$2"
    if [[ "${rc}" == 0 ]]; then
        PASS=$((PASS + 1))
        echo "ok   ${name}"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL ${name}"
    fi
}
reset_logs() { : >"${FAKE_SQL}"; : >"${FAKE_RMAN}"; }

reset_logs
LAB_FRA_SIZE=20G "${SUT}" "${WORK}/fra" >"${WORK}/out" 2>&1 && rc=0 || rc=$?
check "online run exits 0" "${rc}"
grep -q 'db_recovery_file_dest_size = 20480M' "${FAKE_SQL}" && rc=0 || rc=1
check "size 20G = 20480M" "${rc}"
grep -q "ARCHIVELOG '/fra/a1.arc'" "${FAKE_RMAN}" && grep -q 'CROSSCHECK ARCHIVELOG ALL' "${FAKE_RMAN}" && rc=0 || rc=1
check "rman gets crosscheck and the delete list" "${rc}"
grep -q "name = 'LAB_BASELINE'" "${FAKE_SQL}" && rc=0 || rc=1
check "purge selects relative to LAB_BASELINE" "${rc}"
grep -q "db_recovery_file_dest = '${WORK}/fra'" "${FAKE_SQL}" && rc=0 || rc=1
check "directory set when there is none" "${rc}"

reset_logs
FAKE_USED_MB=40000 LAB_FRA_SIZE=20G "${SUT}" >"${WORK}/out" 2>&1 && rc=0 || rc=$?
check "usage above size: exit 0" "${rc}"
grep -q 'db_recovery_file_dest_size = 50000M' "${FAKE_SQL}" && grep -q 'raised' "${WORK}/out" && rc=0 || rc=1
check "usage above size: raised to usage + 25 percent, WARN" "${rc}"

reset_logs
LAB_FRA_PURGE=false "${SUT}" >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && ! -s "${FAKE_RMAN}" ]] && rc=0 || rc=1
check "LAB_FRA_PURGE=false: size only" "${rc}"

LAB_FRA_SIZE=20GB "${SUT}" >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 1 ]] && rc=0 || rc=1
check "bad LAB_FRA_SIZE is an error (exit 1)" "${rc}"
LAB_FRA_PURGE=maybe "${SUT}" >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 1 ]] && rc=0 || rc=1
check "bad LAB_FRA_PURGE is an error (exit 1)" "${rc}"
"${SUT}" --gibts-nicht >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 2 ]] && rc=0 || rc=1
check "unknown option: usage, exit 2" "${rc}"

reset_logs
"${SUT}" --dry-run >"${WORK}/out" 2>&1 && rc=0 || rc=$?
[[ "${rc}" == 0 && ! -s "${FAKE_SQL}" ]] && rc=0 || rc=1
check "--dry-run connects to nothing" "${rc}"

echo "${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" == 0 ]]
