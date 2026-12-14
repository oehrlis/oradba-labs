#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_health.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-14
# Version....: 0.3.0
# Purpose....: Container healthcheck of the lab databases: the image's own
#              probe first, then what the probe does not see - a database that
#              is open but stuck: instance SUSPENDED, archiver STOPPED/FAILED,
#              a local archive destination in ERROR, recovery area full.
# Notes......: - Runs INSIDE the database container (compose healthcheck,
#                common/scripts is mounted at /opt/oracle/common/scripts).
#              - No session while dbca runs (ORA-12721 during "Altering
#                charactersets", docs/setup-contract.md): exit 1 at once.
#              - Image probe: EE/oradba-docker checkDBLockStatus.sh (lock-aware),
#                else checkDBStatus.sh (Free). The Oracle probes read only
#                v$database.open_mode - an archiver stuck instance stays
#                READ WRITE and was reported healthy.
#              - The reason of an unhealthy result goes to stderr; docker
#                inspect shows it in .State.Health.Log.
#              - Exit 0 healthy, 1 unhealthy (Docker knows no other codes).
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
# CHANGE LOG:
# 2026-12-14  oes  Initial release (archiver check)                   0.3.0
# ------------------------------------------------------------------------------
set -euo pipefail
SCRIPT_NAME=$(basename "$0")
# a probe that hangs (sessions waiting on the archiver) is a finding, not a pass
PROBE_TIMEOUT=${LAB_HEALTH_TIMEOUT:-20}

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} [--dry-run] [--help]

  Lab database healthcheck: image probe, then instance/archiver/recovery area.
  Exit 0 healthy, 1 unhealthy (reason on stderr).

Options:
  -d, --dry-run   Show which image probe would run, check nothing
  -y, --yes       Accepted for the OraDBA flag set (no prompts here)
      --delete    Accepted for the OraDBA flag set (nothing is deleted)
  -h, --help      Show this help and exit
EOF
}

unhealthy() {
    echo "UNHEALTHY: $*" >&2
    exit 1
}

# ------------------------------------------------------------------------------
# Function: image_probe
# Purpose.: Path of the image's own probe (empty if the image has none)
# ------------------------------------------------------------------------------
image_probe() {
    local f
    for f in "${ORACLE_BASE:-/opt/oracle}/${CHECK_DB_LOCK_FILE:-none}" \
        "${SCRIPT_BASE_DIR:-${ORACLE_BASE:-/opt/oracle}}/${CHECK_DB_FILE:-none}"; do
        if [[ -x "${f}" ]]; then
            echo "${f}"
            return 0
        fi
    done
}

# ------------------------------------------------------------------------------
# Function: archiver_state
# Purpose.: One row as SYSDBA: database_status|archiver|log_mode|dest_errors|fra_full
# Output..: the row (pipe separated)
# ------------------------------------------------------------------------------
archiver_state() {
    local sid
    sid="${ORACLE_SID:-}"
    if [[ -z "${sid}" ]]; then
        sid=$(ps -eo args= | sed -n 's/^ora_pmon_//p' | sed -n 1p)
    fi
    [[ -n "${sid}" ]] || unhealthy "no ora_pmon process - instance down"
    # quoted heredoc: v$ views must reach sqlplus unexpanded
    ORACLE_SID="${sid}" timeout "${PROBE_TIMEOUT}" "${ORACLE_HOME}/bin/sqlplus" -s -L / as sysdba <<'SQL'
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 200 TRIMSPOOL ON
WHENEVER SQLERROR EXIT FAILURE
SELECT i.database_status || '|' || i.archiver || '|' || d.log_mode || '|' ||
       (SELECT COUNT(*) FROM v$archive_dest a
         WHERE a.status = 'ERROR' AND a.target = 'PRIMARY' AND a.destination IS NOT NULL) || '|' ||
       (SELECT COUNT(*) FROM v$recovery_file_dest f
         WHERE f.space_limit > 0 AND f.space_used - f.space_reclaimable >= f.space_limit)
  FROM v$instance i, v$database d;
EXIT
SQL
}

main() {
    local probe row rc=0 status archiver log_mode dest_err fra_full
    case "${1:-}" in
        -h | --help) usage; exit 0 ;;
        -d | --dry-run) echo "image probe: $(image_probe || true), then archiver check"; exit 0 ;;
        -y | --yes | --delete | "") ;;
        *) echo "ERROR: unknown option $1" >&2; usage >&2; exit 1 ;;
    esac
    # [d]bca does not match this command line itself
    if pgrep -f '[d]bca' >/dev/null; then unhealthy "dbca is running - no session yet"; fi
    probe=$(image_probe || true)
    [[ -n "${probe}" ]] || unhealthy "image has no probe (CHECK_DB_LOCK_FILE / CHECK_DB_FILE)"
    "${probe}" >/dev/null 2>&1 || rc=$?
    [[ "${rc}" -eq 0 ]] || unhealthy "image probe ${probe##*/} returned ${rc}"

    rc=0
    row=$(archiver_state) || rc=$?
    if [[ "${rc}" -eq 124 ]]; then unhealthy "SYSDBA probe hung for ${PROBE_TIMEOUT} s (archiver stuck?)"; fi
    [[ "${rc}" -eq 0 ]] || unhealthy "SYSDBA probe failed (${rc}): ${row//[[:space:]]/ }"
    row="${row//[[:space:]]/}"
    IFS='|' read -r status archiver log_mode dest_err fra_full <<<"${row}"
    [[ "${status}" == "ACTIVE" ]] || unhealthy "instance ${status:-unknown} (v\$instance.database_status)"
    if [[ "${log_mode}" == "ARCHIVELOG" ]]; then
        case "${archiver}" in
            STOPPED | FAILED) unhealthy "archiver ${archiver} (v\$instance.archiver)" ;;
            *) ;;
        esac
        [[ "${dest_err:-0}" == "0" ]] || unhealthy "${dest_err} archive destination(s) in ERROR (v\$archive_dest) - archiver stuck"
        [[ "${fra_full:-0}" == "0" ]] || unhealthy "recovery area full (ORA-19809) - archived logs cannot be written"
    fi
    exit 0
}

main "$@"
# --- EOF ----------------------------------------------------------------------
