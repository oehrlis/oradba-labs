#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_fra.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-27
# Version....: 0.3.0
# Purpose....: Keep the fast recovery area of a lab database from filling up:
#              fixed size (LAB_FRA_SIZE) and deletion of the archived logs the
#              lab does not need (ORA-19809 / ORA-16038 otherwise).
# Notes......: - Runs INSIDE the database container (common/scripts is mounted
#                at /opt/oracle/common/scripts). Two entry points:
#                  startup hook  lab_fra.sh [<fra_dir>]   database open, at
#                                every start, before create_lab_baseline.sh
#                  labctl fra    lab_fra.sh --offline     database down:
#                                STARTUP MOUNT, same steps, SHUTDOWN. The only
#                                way out of an area that is already full - the
#                                instance cannot open, so no startup hook runs.
#              - Purge: archived logs generated after LAB_BASELINE (first
#                change >= its SCN) are deleted. FLASHBACK DATABASE to the
#                restore point needs the flashback logs and redo up to the
#                restore point SCN, nothing newer. Without LAB_BASELINE every
#                archived log goes. Lab databases have no backups, so no
#                archived log is ever reclaimable by itself.
#              - Size: LAB_FRA_SIZE (default 20G, <n>M or <n>G). Flashback logs
#                of the guaranteed restore point grow to about the database
#                size, so the size must be at least that. If usage after the
#                purge is already above it, the size is raised to usage + 25 %
#                (WARN) - the instance must be able to run.
#              - A failing purge or resize is a WARN, never an exit: a repair
#                script must not stop the start. A wrong LAB_FRA_SIZE or
#                LAB_FRA_PURGE is an error (exit 1).
#              - LAB_FRA_PURGE=false: size only, no deletion.
# Usage......: lab_fra.sh [--offline] [--dry-run] [<fra_dir>]
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
# CHANGE LOG:
# 2026-12-27  oes  Initial release (fixed size, purge, offline mode)  0.3.0
# ------------------------------------------------------------------------------
set -euo pipefail

SCRIPT_NAME=$(basename "$0")
RESTORE_POINT="LAB_BASELINE"
FRA_SIZE="${LAB_FRA_SIZE:-20G}"
PURGE="${LAB_FRA_PURGE:-true}"
DRY_RUN="FALSE"
OFFLINE="FALSE"
FRA_DIR=""
MOUNTED="FALSE"
PFILE=""

log_info() { echo "$(date '+%Y-%m-%d %H:%M:%S') INFO  ${SCRIPT_NAME}: $*"; }
log_warn() { echo "$(date '+%Y-%m-%d %H:%M:%S') WARN  ${SCRIPT_NAME}: $*" >&2; }
die() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') ERROR ${SCRIPT_NAME}: $*" >&2
    exit 1
}

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} [--offline] [--dry-run] [--help] [<fra_dir>]

  Fixed recovery area size and purge of the archived logs a lab does not need.
  <fra_dir> is used only if the database has no recovery area yet.

Options:
  --offline       Database down: STARTUP MOUNT, same steps, SHUTDOWN IMMEDIATE
  -d, --dry-run   Show the plan, connect to nothing
  -y, --yes       Accepted for the OraDBA flag set (no prompts here)
  -h, --help      Show this help and exit

Environment:
  LAB_FRA_SIZE=${FRA_SIZE} (<n>M or <n>G), LAB_FRA_PURGE=${PURGE} (true|false)
EOF
}

# ------------------------------------------------------------------------------
# Function: to_mb
# Purpose.: <n>M / <n>G to megabytes; anything else is an error
# ------------------------------------------------------------------------------
to_mb() {
    local v="$1"
    case "${v}" in
        [1-9]*[0-9]M | [1-9]M) echo "${v%M}" ;;
        [1-9]*[0-9]G | [1-9]G) echo $((${v%G} * 1024)) ;;
        *) die "LAB_FRA_SIZE='${v}' unknown - use <n>M or <n>G, e.g. 20G" ;;
    esac
}

# ------------------------------------------------------------------------------
# Function: to_bool
# Purpose.: true|yes|1 -> TRUE, false|no|0 -> FALSE; anything else is an error
# ------------------------------------------------------------------------------
to_bool() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        true | yes | 1) echo "TRUE" ;;
        false | no | 0) echo "FALSE" ;;
        *) die "LAB_FRA_PURGE='$1' unknown - use true|false" ;;
    esac
}

sysdba() { "${ORACLE_HOME}/bin/sqlplus" -s -L / as sysdba; }

# ------------------------------------------------------------------------------
# Function: find_sid
# Purpose.: ORACLE_SID from the environment (Free sets it), the running
#           ora_pmon process, or the .<SID>.created marker of the data directory
# ------------------------------------------------------------------------------
find_sid() {
    local sid="${ORACLE_SID:-}" f
    if [[ -z "${sid}" ]]; then
        sid=$(ps -eo args= | sed -n 's/^ora_pmon_//p' | sed -n 1p)
    fi
    if [[ -z "${sid}" ]]; then
        for f in "${ORACLE_BASE:-/opt/oracle}"/oradata/.*.created; do
            [[ -e "${f}" ]] || continue
            sid="${f##*/.}"
            sid="${sid%.created}"
            break
        done
    fi
    [[ -n "${sid}" ]] || die "ORACLE_SID not known (no environment, no ora_pmon, no .<SID>.created)"
    echo "${sid}"
}

# ------------------------------------------------------------------------------
# Function: query_one
# Purpose.: One scalar from a SELECT (argument), whitespace removed
# ------------------------------------------------------------------------------
query_one() {
    printf 'SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 500\nWHENEVER SQLERROR EXIT FAILURE\n%s\nEXIT\n' "$1" |
        sysdba | tr -d '[:space:]'
}

# ------------------------------------------------------------------------------
# Function: offline_stop
# Purpose.: EXIT trap of --offline: SHUTDOWN IMMEDIATE and remove the pfile
# ------------------------------------------------------------------------------
offline_stop() {
    if [[ "${MOUNTED}" == "TRUE" ]]; then
        printf 'SHUTDOWN IMMEDIATE\nEXIT\n' | sysdba >/dev/null 2>&1 ||
            log_warn "SHUTDOWN IMMEDIATE failed - the container stop ends the instance"
        MOUNTED="FALSE"
    fi
    if [[ -n "${PFILE}" ]]; then rm -f "${PFILE}"; fi
}

# ------------------------------------------------------------------------------
# Function: offline_start
# Purpose.: STARTUP MOUNT from the spfile in the bind-mounted dbconfig / oradata
#           (a one-off container has no symlink in $ORACLE_HOME/dbs)
# ------------------------------------------------------------------------------
offline_start() {
    local sid spfile
    sid=$(find_sid)
    export ORACLE_SID="${sid}"
    spfile=$(find "${ORACLE_BASE:-/opt/oracle}/dbconfig" "${ORACLE_BASE:-/opt/oracle}/oradata" \
        -name "spfile${sid}.ora" 2>/dev/null | sed -n 1p || true)
    [[ -n "${spfile}" ]] || die "no spfile${sid}.ora below ${ORACLE_BASE:-/opt/oracle}/dbconfig or /oradata"
    PFILE=$(mktemp)
    trap offline_stop EXIT
    printf "spfile='%s'\n" "${spfile}" >"${PFILE}"
    log_info "STARTUP MOUNT ${sid} (spfile ${spfile})"
    printf 'WHENEVER SQLERROR EXIT FAILURE\nSTARTUP MOUNT PFILE=%s\nEXIT\n' "${PFILE}" | sysdba >/dev/null ||
        die "STARTUP MOUNT failed - alert log: \$ORACLE_BASE/diag/rdbms/*/*/trace/alert_*.log"
    MOUNTED="TRUE"
}

# ------------------------------------------------------------------------------
# Function: purge_archivelogs
# Purpose.: Delete the archived logs generated after LAB_BASELINE (all without
#           a baseline); WARN on failure
# ------------------------------------------------------------------------------
purge_archivelogs() {
    local cmds n
    # quoted: v$ views and quotes reach sqlplus unexpanded; the restore point name is a constant
    cmds=$(sysdba <<'SQL'
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 500 TRIMSPOOL ON
WHENEVER SQLERROR EXIT FAILURE
SELECT 'DELETE NOPROMPT ARCHIVELOG ''' || a.name || ''';'
  FROM v$archived_log a
 WHERE a.deleted = 'NO' AND a.name IS NOT NULL
   AND a.first_change# >= NVL((SELECT MIN(scn) FROM v$restore_point WHERE name = 'LAB_BASELINE'), 0);
EXIT
SQL
    ) || {
        log_warn "archived logs not listed - recovery area not purged"
        return 0
    }
    n=$(grep -c '^DELETE NOPROMPT' <<<"${cmds}" || true)
    if ((n == 0)); then
        log_info "no archived logs to delete (${RESTORE_POINT} and older are kept)"
        return 0
    fi
    # CROSSCHECK first: files removed by hand would make the DELETE fail
    if {
        echo "CROSSCHECK ARCHIVELOG ALL;"
        grep '^DELETE NOPROMPT' <<<"${cmds}"
        echo "DELETE NOPROMPT EXPIRED ARCHIVELOG ALL;"
    } | "${ORACLE_HOME}/bin/rman" target / >/dev/null; then
        log_info "deleted ${n} archived logs generated after ${RESTORE_POINT}"
    else
        log_warn "RMAN delete of ${n} archived logs failed - check v\$recovery_area_usage"
    fi
}

# ------------------------------------------------------------------------------
# Function: set_size
# Purpose.: Fixed size: LAB_FRA_SIZE, or usage + 25 % if usage is above it;
#           sets the recovery area directory if there is none; WARN on failure
# ------------------------------------------------------------------------------
set_size() {
    local want_mb="$1" used_mb dest
    used_mb=$(query_one "SELECT NVL(MAX(CEIL(space_used / 1048576)), 0) FROM v\$recovery_file_dest;") || {
        log_warn "recovery area usage not readable - size not set"
        return 0
    }
    [[ "${used_mb}" =~ ^[0-9]+$ ]] || {
        log_warn "recovery area usage '${used_mb}' not numeric - size not set"
        return 0
    }
    if ((used_mb * 125 / 100 > want_mb)); then
        want_mb=$((used_mb * 125 / 100))
        log_warn "recovery area already holds ${used_mb} MB (flashback logs, not reclaimable) - size raised to ${want_mb} MB"
    fi
    dest=$(query_one "SELECT value FROM v\$parameter WHERE name = 'db_recovery_file_dest';") || dest=""
    # the size has to be set before the directory
    if printf 'WHENEVER SQLERROR EXIT FAILURE\nALTER SYSTEM SET db_recovery_file_dest_size = %sM SCOPE=BOTH;\nEXIT\n' \
        "${want_mb}" | sysdba >/dev/null; then
        log_info "db_recovery_file_dest_size = ${want_mb} MB (used ${used_mb} MB)"
    else
        log_warn "ALTER SYSTEM SET db_recovery_file_dest_size = ${want_mb}M failed"
    fi
    if [[ -z "${dest}" && -n "${FRA_DIR}" ]]; then
        mkdir -p "${FRA_DIR}"
        if printf 'WHENEVER SQLERROR EXIT FAILURE\nALTER SYSTEM SET db_recovery_file_dest = '\''%s'\'' SCOPE=BOTH;\nEXIT\n' \
            "${FRA_DIR}" | sysdba >/dev/null; then
            log_info "db_recovery_file_dest = ${FRA_DIR}"
        else
            log_warn "ALTER SYSTEM SET db_recovery_file_dest failed"
        fi
    fi
}

main() {
    local size_mb
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help)
                usage
                exit 0
                ;;
            -d | --dry-run) DRY_RUN="TRUE" ;;
            -y | --yes) ;;
            --offline) OFFLINE="TRUE" ;;
            -*)
                echo "ERROR: unknown option $1" >&2
                usage >&2
                exit 2
                ;;
            *) FRA_DIR="$1" ;;
        esac
        shift
    done
    size_mb=$(to_mb "${FRA_SIZE}")
    PURGE=$(to_bool "${PURGE}")
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: mode $([[ "${OFFLINE}" == "TRUE" ]] && echo offline || echo online), size ${size_mb} MB, purge ${PURGE}, dir '${FRA_DIR:-none}'"
        exit 0
    fi
    : "${ORACLE_HOME:?ORACLE_HOME not set - run inside the database container}"
    if [[ "${OFFLINE}" == "TRUE" ]]; then offline_start; fi
    if [[ "${PURGE}" == "TRUE" ]]; then purge_archivelogs; else log_info "LAB_FRA_PURGE=false - no archived logs deleted"; fi
    set_size "${size_mb}"
}

main "$@"
# --- EOF ----------------------------------------------------------------------
