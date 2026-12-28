#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_verify.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-14
# Version....: 0.3.0
# Purpose....: Verify a running lab: container health, database state, Unified
#              Auditing, restore point, recovery area usage (WARN from 80 %),
#              instance not SUSPENDED and archiver not stuck (lab_health.sh),
#              listener connection per PDB, expected lab accounts - and print
#              the connect strings.
# Notes......: - Called by labs/<name>/verify.sh. Reads everything from the
#                running containers (docker port, v$instance, v$pdbs).
#              - The connection test logs in as SYSTEM through the listener
#                inside the container; the password comes from the container
#                environment via stdin, it never reaches argv.
#              - VERIFY_PROFILE=snapshot: no baseline / recovery area / Unified
#                Auditing requirement (labs dict26, dict19).
#              - VERIFY_PROFILE=copy: no restore point, no recovery area check
#                (labs that reset by data directory copy, tde26); archivelog
#                mode is shown, not required.
#              - Exit 0 all checks passed, 1 at least one check failed. A WARN
#                does not fail the run.
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
# CHANGE LOG:
# 2026-11-13  oes  Initial release                                    0.1.0
# 2026-11-25  oes  VERIFY_PROFILE=snapshot (dict26/dict19)             0.2.2
# 2026-12-03  oes  only db19/db26 containers (app simulator ignored)  0.2.3
# 2026-12-14  oes  unpublished port = FAIL with name; archiver check  0.3.0
# 2026-12-28  oes  VERIFY_PROFILE=copy, service db26b                  0.3.0
# ------------------------------------------------------------------------------

# ------------------------------------------------------------------------------
# Default Values
# ------------------------------------------------------------------------------
set -euo pipefail
SCRIPT_NAME=$(basename "$0")
FAILED=0
COMPOSE=${COMPOSE:-"docker"}
# In-container prefix for a local SYSDBA login: ORACLE_SID from the image environment or from ora_pmon_<SID>
# (same as labctl.sh - the EE images export ORACLE_SID only inside their start script)
# shellcheck disable=SC2016  # expands inside the container
SID_ENV='export ORAENV_ASK=NO ORACLE_SID="${ORACLE_SID:-$(ps -eo args= | sed -n "s/^ora_pmon_//p" | head -n 1)}";'

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} <lab> [PDB:ACCOUNT,ACCOUNT ...]

  Verify a running lab and print its connect strings.

Options:
  -h, --help      Show this help and exit

EOF
}

# lower-case without bash 4 (${var,,}): macOS ships bash 3.2
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

ok() { echo "  OK    $*"; }
warn() { echo "  WARN  $*" >&2; }
fail() {
    echo "  FAIL  $*" >&2
    FAILED=1
}

# ------------------------------------------------------------------------------
# Function: q
# Purpose.: Run one SQL query as SYSDBA in a container, return trimmed result
# Args....: $1  container, $2  SQL statement (without terminator)
# Output..: query result, rows separated by blanks
# Depends.: docker
# Example.: q seclab-db19 "SELECT open_mode FROM v\$database"
# ------------------------------------------------------------------------------
q() {
    # shellcheck disable=SC2016  # expands inside the container
    printf 'SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 200\n%s;\n' "$2" |
        ${COMPOSE} exec -i "$1" bash -c "${SID_ENV}"' "${ORACLE_HOME}/bin/sqlplus" -s -L / as sysdba' |
        tr -s '[:space:]' ' ' | sed -e 's/^ //' -e 's/ $//'
}

# ------------------------------------------------------------------------------
# Function: listener_login
# Purpose.: Log in as SYSTEM through the container listener to a service
# Args....: $1  container, $2  service name
# Returns.: 0 login worked, 1 otherwise
# Depends.: docker
# Example.: listener_login seclab-db26 DEMOPDB
# ------------------------------------------------------------------------------
listener_login() {
    local out
    # shellcheck disable=SC2016  # expands inside the container
    out=$(${COMPOSE} exec -i -e SVC="$2" "$1" bash -c \
        'printf "connect system/\"%s\"@//localhost:1521/%s\nSELECT '"'"'LOGIN_OK'"'"' FROM dual;\n" "${ORACLE_PWD}" "${SVC}" |
         "${ORACLE_HOME}/bin/sqlplus" -s -L /nolog' 2>&1 || true)
    [[ "${out}" == *LOGIN_OK* ]]
}

# ------------------------------------------------------------------------------
# Function: archiver_check
# Purpose.: An open database can still be stuck: instance SUSPENDED, archiver
#           STOPPED/FAILED, archive destination in ERROR (same checks as the
#           healthcheck common/scripts/lab_health.sh)
# Args....: $1  container
# ------------------------------------------------------------------------------
archiver_check() {
    local c="$1" row status archiver log_mode dest_err
    row=$(q "${c}" "SELECT i.database_status || '|' || i.archiver || '|' || d.log_mode || '|' || (SELECT COUNT(*) FROM v\$archive_dest a WHERE a.status = 'ERROR' AND a.target = 'PRIMARY' AND a.destination IS NOT NULL) FROM v\$instance i, v\$database d")
    IFS='|' read -r status archiver log_mode dest_err <<<"${row}"
    if [[ "${status}" == "ACTIVE" ]]; then ok "instance ACTIVE"; else fail "${c}: instance ${status:-unknown} (v\$instance.database_status)"; fi
    if [[ "${log_mode}" != "ARCHIVELOG" ]]; then
        return 0
    fi
    if [[ "${archiver}" == "STOPPED" || "${archiver}" == "FAILED" || "${dest_err:-0}" != "0" ]]; then
        fail "${c}: archiver ${archiver:-unknown}, ${dest_err:-?} archive destination(s) in ERROR - archiver stuck (recovery area full?)"
    else
        ok "archiver ${archiver}, no archive destination in ERROR"
    fi
}

# ------------------------------------------------------------------------------
# Function: component_check
# Purpose.: Registered components (DBA_REGISTRY.VERSION_FULL) must match the
#           binary version (issue #3: JAVAVM 23.26.3 in a 23.26.4 home, ORA-29548).
#           26ai only: on 19c the registry reports the base release, so the
#           comparison does not apply there.
# Args....: $1  container, $2  version_full of the instance
# ------------------------------------------------------------------------------
component_check() {
    local c="$1" ver="$2" bad
    if [[ "${ver}" != 23.* ]]; then
        return 0
    fi
    bad=$(q "${c}" "SELECT LISTAGG(comp_id || ' ' || version_full, ', ') WITHIN GROUP (ORDER BY comp_id) FROM dba_registry WHERE status NOT IN ('REMOVED', 'OPTION OFF') AND version_full IS NOT NULL AND version_full <> '${ver}'")
    if [[ -z "${bad}" ]]; then
        ok "registry components at binary version ${ver}"
    else
        fail "${c}: registry components differ from binary ${ver}: ${bad} - run datapatch (LAB_DATAPATCH=true in lab.env, restart)"
    fi
}

# ------------------------------------------------------------------------------
# Function: verify_container
# Purpose.: All checks for one lab database container
# Args....: $1  container
# Output..: OK/FAIL lines, connect strings
# Depends.: docker, nc
# ------------------------------------------------------------------------------
verify_container() {
    local c="$1" health port sid pdbs pdb svc domain val spec u
    shift
    # docker port exits non-zero without a mapping - under pipefail that ended the
    # whole run without a message; keep going and report it below
    port=$(${COMPOSE} port "${c}" 1521/tcp 2>/dev/null || true)
    port="${port%%$'\n'*}"
    port="${port##*:}"
    sid=$(q "${c}" "SELECT instance_name FROM v\$instance")
    pdbs=$(q "${c}" "SELECT LISTAGG(name, ' ') WITHIN GROUP (ORDER BY con_id) FROM v\$pdbs WHERE name <> 'PDB\$SEED'")
    echo "== ${c}"
    if [[ -z "${port}" ]]; then
        fail "${c}: port 1521/tcp not published (${COMPOSE} port ${c} 1521/tcp is empty) - check ports: in compose.yml"
    fi

    health=$(${COMPOSE} inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${c}")
    if [[ "${health}" == "healthy" ]]; then ok "container healthy"; else fail "container health: ${health:-none}"; fi

    val=$(q "${c}" "SELECT version_full FROM v\$instance")
    ok "version ${val}"
    component_check "${c}" "${val}"
    val=$(q "${c}" "SELECT open_mode || ' / ' || log_mode FROM v\$database")
    archiver_check "${c}"
    if [[ "${VERIFY_PROFILE:-}" == "snapshot" ]]; then
        # dictionary snapshot labs: no baseline, no recovery area, archivelog off is fine
        if [[ "${val}" == "READ WRITE / NOARCHIVELOG" ]]; then ok "CDB ${sid}: ${val}"; else fail "CDB ${sid}: ${val} (snapshot labs run NOARCHIVELOG)"; fi
        val=$(q "${c}" "SELECT value FROM v\$option WHERE parameter = 'Unified Auditing'")
        ok "Unified Auditing option: ${val:-n/a} (informational)"
    elif [[ "${VERIFY_PROFILE:-}" == "copy" ]]; then
        # reset by data directory copy: no restore point, no flashback logs, no recovery area to watch
        if [[ "${val}" == "READ WRITE / ARCHIVELOG" || "${val}" == "READ WRITE / NOARCHIVELOG" ]]; then ok "CDB ${sid}: ${val}"; else fail "CDB ${sid}: ${val}"; fi
        val=$(q "${c}" "SELECT value FROM v\$option WHERE parameter = 'Unified Auditing'")
        if [[ "${val}" == "TRUE" ]]; then ok "Unified Auditing pure mode"; else fail "Unified Auditing: ${val}"; fi
    else
        if [[ "${val}" == "READ WRITE / ARCHIVELOG" ]]; then ok "CDB ${sid}: ${val}"; else fail "CDB ${sid}: ${val}"; fi
        val=$(q "${c}" "SELECT value FROM v\$option WHERE parameter = 'Unified Auditing'")
        if [[ "${val}" == "TRUE" ]]; then ok "Unified Auditing pure mode"; else fail "Unified Auditing: ${val}"; fi
        val=$(q "${c}" "SELECT COUNT(*) FROM v\$restore_point WHERE name = 'LAB_BASELINE' AND guarantee_flashback_database = 'YES'")
        if [[ "${val}" == "1" ]]; then ok "restore point LAB_BASELINE (make reset)"; else fail "restore point LAB_BASELINE missing"; fi
        # archived logs of every reset incarnation stay in the recovery area (no backups,
        # nothing reclaimable); at 100 % the instance stops with ORA-16038 at the next start
        val=$(q "${c}" "SELECT ROUND(SUM(percent_space_used - percent_space_reclaimable)) FROM v\$recovery_area_usage")
        if [[ ! "${val:-0}" =~ ^[0-9]+$ ]]; then
            warn "recovery area usage not readable: ${val}"
        elif ((${val:-0} < 80)); then
            ok "recovery area ${val:-0} % used"
        else
            warn "recovery area ${val} % used - archived logs of earlier incarnations fill it (ORA-19809 at 100 %)"
        fi
    fi
    if [[ -n "${port}" ]]; then
        if nc -z 127.0.0.1 "${port}" 2>/dev/null; then
            ok "listener reachable on 127.0.0.1:${port}"
        else
            fail "${c}: listener port 127.0.0.1:${port} not reachable"
        fi
    fi

    domain=$(q "${c}" "SELECT value FROM v\$parameter WHERE name = 'db_domain'")
    for pdb in ${pdbs}; do
        val=$(q "${c}" "SELECT open_mode FROM v\$pdbs WHERE name = '${pdb}'")
        if [[ "${val}" == "READ WRITE" ]]; then ok "PDB ${pdb} READ WRITE"; else fail "PDB ${pdb}: ${val:-missing}"; fi
        svc="$(lower "${pdb}")${domain:+.${domain}}"
        if listener_login "${c}" "${svc}"; then ok "login SYSTEM@${svc} via listener"; else fail "login SYSTEM@${svc} via listener"; fi
    done
    for spec in "$@"; do
        pdb="${spec%%:*}"
        local list="${spec#*:}"
        for u in ${list//,/ }; do
            val=$(q "${c}" "SELECT COUNT(*) FROM cdb_users u JOIN v\$pdbs p ON p.con_id = u.con_id WHERE p.name = '${pdb}' AND u.username = '${u}'")
            if [[ "${val}" == "1" ]]; then ok "account ${u} in ${pdb}"; else fail "account ${u} missing in ${pdb}"; fi
        done
    done

    echo "  Connect (password in lab.env, never on the command line):"
    echo "    make connect LAB=${LAB} DB=${c#"${LAB}"-}    # sqlplus / as sysdba in the container"
    echo "    sql system@//localhost:${port:-<not published>}/$(lower "${sid}")${domain:+.${domain}}"
    for pdb in ${pdbs}; do
        echo "    sql system@//localhost:${port:-<not published>}/$(lower "${pdb}")${domain:+.${domain}}"
    done
}

main() {
    case "${1:-}" in
        -h | --help)
            usage
            exit 0
            ;;
        "")
            usage
            exit 1
            ;;
    esac
    LAB="$1"
    local list c name svc
    shift
    # database services only (db19, db26) - the audit26 app simulator has no listener and no PDB to check
    list=$(${COMPOSE} ps --filter "label=com.docker.compose.project=oradba-labs-${LAB}" \
        --format '{{.Names}} {{.Label "com.docker.compose.service"}}' | sort |
        while read -r name svc; do
            case "${svc}" in
                db19 | db26 | db26b) echo "${name}" ;;
                *) ;;
            esac
        done)
    if [[ -z "${list}" ]]; then
        echo "ERROR: lab ${LAB} is not running - make up LAB=${LAB}" >&2
        exit 1
    fi
    for c in ${list}; do
        verify_container "${c}" "$@"
    done
    if ((FAILED)); then
        echo "RESULT: lab ${LAB} has failed checks (see FAIL above)" >&2
        exit 1
    fi
    echo "RESULT: lab ${LAB} ready"
}

main "$@"
# --- EOF ----------------------------------------------------------------------
