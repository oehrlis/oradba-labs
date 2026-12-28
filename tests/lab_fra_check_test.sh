#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_fra_check_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.28
# Revision...: v0.1.0
# Purpose....: Test common/scripts/lab_fra_check.sh with a stand-in for docker
#              (no container, no database). The stand-in answers inspect, logs
#              and exec from files; nothing here proves the real database
#              output - that needs the lab run. make test calls it.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SUT="${REPO_DIR}/common/scripts/lab_fra_check.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin"
export FAKE_LOG="${WORK}/docker.log" FAKE_SQLIN="${WORK}/sqlin.log"
PASS=0 FAIL=0

# stand-in docker; scenario by variables:
#  FAKE_STATE (default "running 0"), FAKE_HEALTH (healthy), FAKE_ENV_SIZE (20G), FAKE_LIMIT_MB, FAKE_USED_MB,
#  FAKE_HOOKLOG (1 = hook lines in logs), FAKE_SPFILE (path or empty), FAKE_FOUND (1 = spfile file exists),
#  FAKE_RP (1 = restore point), FAKE_SWITCH_FULL_AT (n = n-th log switch reports FULL|yes)
cat >"${WORK}/bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_LOG}"
case "$1" in
    inspect)
        case "$*" in
            *State.Health*) echo "${FAKE_HEALTH-healthy}" ;;
            *Config.Env*) printf 'ORACLE_PWD=Secret_Do_Not_Print\nLAB_FRA_SIZE=%s\nTZ=UTC\n' "${FAKE_ENV_SIZE:-20G}" ;;
            *) [[ "${FAKE_STATE-running 0}" == none ]] && exit 1 || echo "${FAKE_STATE-running 0}" ;;
        esac
        ;;
    logs)
        if [[ "${FAKE_HOOKLOG:-1}" == 1 ]]; then
            echo "2026-12-28 10:00:00 INFO  lab_fra.sh: deleted 4 archived logs generated after LAB_BASELINE"
            echo "2026-12-28 10:00:01 INFO  lab_fra.sh: db_recovery_file_dest_size = 20480 MB (used 3100 MB)"
        fi
        ;;
    exec)
        case "$*" in
            *lab_fra.sh*) echo "lab_fra.sh rollback run" ;;
            *"find "*) [[ "${FAKE_FOUND:-1}" == 1 ]] && echo "/opt/oracle/dbconfig/FREE/spfileFREE.ora" || true ;;
            *)
                in=$(cat)
                printf '%s\n----\n' "${in}" >>"${FAKE_SQLIN}"
                case "${in}" in
                    *"SWITCH LOGFILE"*)
                        n=$(grep -c 'SWITCH LOGFILE' "${FAKE_SQLIN}")
                        if [[ -n "${FAKE_SWITCH_FULL_AT:-}" && ${n} -ge ${FAKE_SWITCH_FULL_AT} ]]; then echo "FULL|yes"; else echo "FULL|no"; fi
                        ;;
                    *"v\$recovery_file_dest"*)
                        echo "DEST|/opt/oracle/oradata/fra|$((${FAKE_LIMIT_MB:-20480} * 1048576))|$((${FAKE_USED_MB:-3100} * 1048576))|0|12"
                        echo "AREA|ARCHIVED LOG|3.5|0|9"
                        echo "AREA|FLASHBACK LOG|11.9|0|3"
                        echo "PARAM|db_recovery_file_dest|/opt/oracle/oradata/fra"
                        echo "PARAM|spfile|${FAKE_SPFILE-/opt/oracle/dbconfig/FREE/spfileFREE.ora}"
                        [[ "${FAKE_RP:-1}" == 1 ]] && echo "RP|LAB_BASELINE|YES" || true
                        echo "DB|ARCHIVELOG|RESTORE POINT ONLY"
                        ;;
                esac
                ;;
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
    fi
}
reset_logs() { : >"${FAKE_LOG}"; : >"${FAKE_SQLIN}"; }
run() { PATH="${WORK}/bin:${PATH}" "${SUT}" "$@" >"${WORK}/out" 2>&1 && rc=0 || rc=$?; }
has() { grep -qE -- "$1" "${WORK}/out"; }

# healthy lab: all PASS, exit 0, read only (no ALTER, no SWITCH)
reset_logs
run --lab seclab
[[ "${rc}" == 0 ]] && has '^PASS container seclab-db26' && has '^PASS db_recovery_file_dest_size - 20480 MB' &&
    has '^PASS spfile' && has '^PASS restore point LAB_BASELINE' && ! grep -qE 'ALTER|SWITCH' "${FAKE_SQLIN}" && rc=0 || rc=1
check "healthy lab: PASS, exit 0, no change statement sent" "${rc}"
! grep -q 'Secret_Do_Not_Print' "${WORK}/out" && rc=0 || rc=1
check "container environment: no secret in the output" "${rc}"

# size differs
reset_logs
FAKE_LIMIT_MB=10240 run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL db_recovery_file_dest_size - 10240 MB, expected 20480 MB' && rc=0 || rc=1
check "wrong size: FAIL, exit 1" "${rc}"

# usage >= 90 %
FAKE_USED_MB=19000 run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL recovery area usage - 92 %' && rc=0 || rc=1
check "usage 92 %: FAIL" "${rc}"

# hook did not log
FAKE_HOOKLOG=0 run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL hook log: size set' && has '^FAIL hook log: purge' && rc=0 || rc=1
check "no hook lines in the log: FAIL" "${rc}"

# spfile: pfile start, and spfile not where the offline repair looks
FAKE_SPFILE='' run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL spfile - instance runs on a pfile' && rc=0 || rc=1
check "pfile start: FAIL" "${rc}"
FAKE_FOUND=0 run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL spfile - .*no spfile' && rc=0 || rc=1
check "spfile not below dbconfig/oradata: FAIL" "${rc}"

# restore point missing
FAKE_RP=0 run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL restore point LAB_BASELINE' && rc=0 || rc=1
check "no LAB_BASELINE: FAIL" "${rc}"

# container states: exited names the command, never runs it; unhealthy; missing
reset_logs
FAKE_STATE="exited 1" run --lab seclab
[[ "${rc}" == 1 ]] && has "^FAIL container seclab-db26 - 'exited 1'.*make fra LAB=seclab" && has '^SKIP database checks' &&
    ! grep -qE '^(exec|compose|stop|rm|start|restart)' "${FAKE_LOG}" && rc=0 || rc=1
check "exited: FAIL + SKIP, command named, nothing run" "${rc}"
FAKE_HEALTH=unhealthy run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL container seclab-db26 - running, health .unhealthy.*make down LAB=seclab' && rc=0 || rc=1
check "unhealthy: FAIL, make down / fra / up named" "${rc}"
FAKE_STATE=none run --lab seclab
[[ "${rc}" == 1 ]] && has '^FAIL container seclab-db26 - not found' && rc=0 || rc=1
check "no container: FAIL" "${rc}"

# --dry-run connects to nothing; options
reset_logs
run --lab seclab --simulate-full --dry-run
[[ "${rc}" == 0 && ! -s "${FAKE_LOG}" ]] && rc=0 || rc=1
check "--dry-run: docker not called" "${rc}"
run --gibts-nicht
[[ "${rc}" == 2 ]] && rc=0 || rc=1
check "unknown option: usage, exit 2" "${rc}"
run
[[ "${rc}" == 2 ]] && rc=0 || rc=1
check "no --lab: exit 2" "${rc}"

# --simulate-full: without a terminal and without --yes: refused, nothing changed
reset_logs
run --lab seclab --simulate-full </dev/null
[[ "${rc}" != 0 ]] && ! grep -qE 'ALTER SYSTEM' "${FAKE_SQLIN}" && has 'use --yes' && rc=0 || rc=1
check "--simulate-full without --yes and terminal: refused, no ALTER" "${rc}"

# --simulate-full --yes: size = usage, switches until full, rollback (size back + lab_fra.sh), never down/stop/up
reset_logs
FAKE_SWITCH_FULL_AT=3 run --lab seclab --simulate-full --yes
[[ "${rc}" == 0 ]] && grep -q 'db_recovery_file_dest_size = 3100M' "${FAKE_SQLIN}" &&
    grep -q 'db_recovery_file_dest_size = 20480M' "${FAKE_SQLIN}" &&
    has '^PASS simulate-full: area reaches the limit - after 3 switches' && grep -q 'lab_fra.sh' "${FAKE_LOG}" &&
    has 'rollback done' && ! grep -qE '^(stop|rm|start|restart|compose)' "${FAKE_LOG}" && rc=0 || rc=1
check "--simulate-full --yes: size to usage, 3 switches, rollback, no stop/up" "${rc}"

# not full after the limit: FAIL, rollback still runs
reset_logs
LAB_FRA_CHECK_MAX_SWITCH=4 run --lab seclab --simulate-full --yes
[[ "${rc}" == 1 ]] && has '^FAIL simulate-full' && has 'rollback done' && rc=0 || rc=1
check "area never full: FAIL, rollback runs" "${rc}"

# --hold-full: refused without terminal and --yes; with --yes: size to usage, full, NO rollback, names lab and make fra
reset_logs
run --lab seclab --hold-full </dev/null
[[ "${rc}" != 0 ]] && ! grep -qE 'ALTER SYSTEM' "${FAKE_SQLIN}" && has 'use --yes' && has 'NO rollback: lab seclab' && rc=0 || rc=1
check "--hold-full without --yes and terminal: asks (names lab), refused, no ALTER" "${rc}"
reset_logs
FAKE_SWITCH_FULL_AT=3 run --lab seclab --hold-full --yes
[[ "${rc}" == 0 ]] && grep -q 'db_recovery_file_dest_size = 3100M' "${FAKE_SQLIN}" &&
    ! grep -q 'db_recovery_file_dest_size = 20480M' "${FAKE_SQLIN}" && ! grep -q 'lab_fra.sh' "${FAKE_LOG}" &&
    has '^PASS hold-full: area is full and stays full - lab seclab' && has 'Clean up: make fra LAB=seclab' &&
    ! has 'rollback done' && ! grep -qE '^(stop|rm|start|restart|compose)' "${FAKE_LOG}" && rc=0 || rc=1
check "--hold-full --yes: area full, no rollback (no size reset, no lab_fra.sh), cleanup named" "${rc}"
reset_logs
LAB_FRA_CHECK_MAX_SWITCH=4 run --lab seclab --hold-full --yes
[[ "${rc}" == 1 ]] && has '^FAIL simulate-full.*nothing to hold, rolled back' && has 'rollback done' && rc=0 || rc=1
check "--hold-full but area never full: FAIL, rolled back" "${rc}"
reset_logs
run --lab seclab --hold-full --dry-run
[[ "${rc}" == 0 && ! -s "${FAKE_LOG}" ]] && has 'NOT roll back .clean-up: make fra LAB=seclab' && rc=0 || rc=1
check "--hold-full --dry-run: plan names the cleanup, docker not called" "${rc}"
run --lab seclab --hold-full=1
[[ "${rc}" == 2 ]] && rc=0 || rc=1
check "--hold-full with a value: unknown option, exit 2" "${rc}"
# make: HOLD_FULL accepts known values only
out=$(make -s -C "${REPO_DIR}" fra-check LAB=seclab HOLD_FULL=maybe 2>&1) && rc=1 || rc=0
[[ "${rc}" == 0 && "${out}" == *"HOLD_FULL='maybe' unknown"* ]] && rc=0 || rc=1
check "make HOLD_FULL=maybe: refused" "${rc}"
out=$(make -s -C "${REPO_DIR}" fra-check LAB=seclab HOLD_FULL=1 DRY_RUN=1 2>&1) && rc=0 || rc=1
[[ "${rc}" == 0 && "${out}" == *"--hold-full would"* ]] && rc=0 || rc=1
check "make HOLD_FULL=1 DRY_RUN=1: reaches --hold-full" "${rc}"

echo "${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" == 0 ]]
