#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_fra_check.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-28
# Version....: 0.3.0
# Purpose....: Check the recovery area of a lab database against the contract of
#              lab_fra.sh / startup hook 80 and print PASS / FAIL per check.
# Notes......: - Host side, read only by default: docker inspect, v$recovery_file_dest,
#                v$recovery_area_usage, v$parameter, v$restore_point, v$database,
#                docker logs (hook messages), spfile files in the container.
#              - --simulate-full changes the running database (size set to the
#                current usage, log switches until the area is full) and asks
#                first (--yes skips the question). The rollback is always run:
#                size back to the value before, then lab_fra.sh online (purge of
#                the archived logs). Not rolled back by the script: a stopped or
#                unhealthy container - it names the commands.
#              - --hold-full is --simulate-full without the rollback: the area stays
#                full until make fra LAB=<lab> clears it (test of the repair at the
#                start). Always asks first (--yes skips); names the lab and the
#                clean-up command. Not full after the switches = rolled back.
#              - Never runs reset, rebuild, down or up; it prints the command.
#              - Check not run (container down) = SKIP with the reason, not PASS.
#              - Secrets: no password is read or printed; container environment
#                is parsed for LAB_FRA_SIZE only.
#              - Exit: 0 all PASS, 1 any FAIL or SKIP, 2 usage error.
# Usage......: lab_fra_check.sh --lab <lab> [--db db26] [--simulate-full | --hold-full] [--yes] [--dry-run]
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
# CHANGE LOG:
# 2026-12-28  oes  Initial release (checks, --simulate-full with rollback)  0.3.0
# 2026-12-28  oes  --hold-full (no rollback, make fra clears it)
# ------------------------------------------------------------------------------
set -euo pipefail

SCRIPT_NAME=${0##*/}
COMPOSE="${COMPOSE:-docker}"
LAB=""
DB="db26"
SIMULATE="FALSE"
HOLD="FALSE"
ASSUME_YES="FALSE"
DRY_RUN="FALSE"
MAX_SWITCH="${LAB_FRA_CHECK_MAX_SWITCH:-60}"
CONTAINER=""
PASS=0
FAIL=0
SKIP=0
SQL_OUT=""
ORIG_MB=""
ROLLBACK_PENDING="FALSE"

log_info() { echo "INFO: $*"; }
log_warn() { echo "WARN: $*" >&2; }
die() {
    echo "ERROR: $*" >&2
    exit "${2:-1}"
}

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} --lab <lab> [--db db26] [--simulate-full | --hold-full] [--yes] [--dry-run] [--help]

  Read-only check of the recovery area of <lab>-<db>, PASS / FAIL per check.

Options:
  -l, --lab NAME     Lab (seclab)
  -b, --db NAME      Database service (default db26; only the Oracle-contract service has lab_fra.sh)
      --simulate-full  Fill the area on purpose (size = usage, log switches up to ${MAX_SWITCH}), then roll back
      --hold-full    Like --simulate-full, but NO rollback: the area stays full until: make fra LAB=<lab>
  -y, --yes          No question before --simulate-full
  -d, --dry-run      Show the plan, connect to nothing
  -h, --help         Show this help and exit

Environment: COMPOSE=${COMPOSE}, LAB_FRA_CHECK_MAX_SWITCH=${MAX_SWITCH}
Exit: 0 all PASS, 1 any FAIL or SKIP, 2 usage error
EOF
}

verdict() {
    local v="$1" name="$2" detail="${3:-}"
    case "${v}" in
        PASS) PASS=$((PASS + 1)) ;;
        FAIL) FAIL=$((FAIL + 1)) ;;
        *) SKIP=$((SKIP + 1)) ;;
    esac
    echo "${v} ${name}${detail:+ - ${detail}}"
}

# ------------------------------------------------------------------------------
# Function: sql_run
# Purpose.: SQL from stdin as sysdba in the container; stdout is the result
# ------------------------------------------------------------------------------
sql_run() {
    # shellcheck disable=SC2016  # expands inside the container
    ${COMPOSE} exec -i "${CONTAINER}" bash -c 'export ORAENV_ASK=NO ORACLE_SID="${ORACLE_SID:-$(ps -eo args= | sed -n "s/^ora_pmon_//p" | head -n 1)}"; "${ORACLE_HOME}/bin/sqlplus" -s -L / as sysdba'
}

# ------------------------------------------------------------------------------
# Function: to_mb
# Purpose.: <n>M / <n>G to megabytes (same grammar as lab_fra.sh)
# ------------------------------------------------------------------------------
to_mb() {
    case "$1" in
        [1-9]*[0-9]M | [1-9]M) echo "${1%M}" ;;
        [1-9]*[0-9]G | [1-9]G) echo $((${1%G} * 1024)) ;;
        *) return 1 ;;
    esac
}

# value of a tagged result line: field <n> of the first line starting with <tag>|
field() {
    local tag="$1" n="$2" line f
    while IFS= read -r line; do
        if [[ "${line}" == "${tag}|"* ]]; then
            IFS='|' read -r -a f <<<"${line}"
            echo "${f[n]:-}"
            return 0
        fi
    done <<<"${SQL_OUT}"
    return 0
}

# ------------------------------------------------------------------------------
# Function: query_state
# Purpose.: One sqlplus call, results into SQL_OUT as TAG|field|... lines
# ------------------------------------------------------------------------------
query_state() {
    # quoted heredoc: v$ views reach sqlplus unexpanded
    SQL_OUT=$(sql_run <<'SQL'
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 500 TRIMSPOOL ON
WHENEVER SQLERROR EXIT FAILURE
SELECT 'DEST|' || name || '|' || space_limit || '|' || space_used || '|' || space_reclaimable || '|' || number_of_files FROM v$recovery_file_dest;
SELECT 'AREA|' || file_type || '|' || percent_space_used || '|' || percent_space_reclaimable || '|' || number_of_files FROM v$recovery_area_usage;
SELECT 'PARAM|' || name || '|' || value FROM v$parameter WHERE name IN ('db_recovery_file_dest', 'spfile');
SELECT 'RP|' || name || '|' || guarantee_flashback_database FROM v$restore_point WHERE name = 'LAB_BASELINE';
SELECT 'DB|' || log_mode || '|' || flashback_on FROM v$database;
EXIT
SQL
    ) || return 1
}

# ------------------------------------------------------------------------------
# Function: container_env
# Purpose.: LAB_FRA_SIZE of the container (only that variable leaves this function)
# ------------------------------------------------------------------------------
container_env() {
    local env line
    env=$(${COMPOSE} inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${CONTAINER}" 2>/dev/null) || return 0
    while IFS= read -r line; do
        if [[ "${line}" == LAB_FRA_SIZE=* ]]; then
            echo "${line#LAB_FRA_SIZE=}"
            return 0
        fi
    done <<<"${env}"
    return 0
}

# ------------------------------------------------------------------------------
# Function: check_container
# Purpose.: State of the container; returns 1 when no SQL is possible
# ------------------------------------------------------------------------------
check_container() {
    local st health
    st=$(${COMPOSE} inspect -f '{{.State.Status}} {{.State.ExitCode}}' "${CONTAINER}" 2>/dev/null || true)
    if [[ -z "${st}" ]]; then
        verdict FAIL "container ${CONTAINER}" "not found - make up LAB=${LAB}"
        return 1
    fi
    health=$(${COMPOSE} inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${CONTAINER}" 2>/dev/null || true)
    case "${st}" in
        running*)
            if [[ "${health}" == "healthy" ]]; then
                verdict PASS "container ${CONTAINER}" "running, healthy"
            else
                verdict FAIL "container ${CONTAINER}" "running, health '${health:-none}' - if the database is down: make down LAB=${LAB}, make fra LAB=${LAB}, make up LAB=${LAB}"
                [[ "${health}" == "starting" ]] || return 1
            fi
            ;;
        *)
            verdict FAIL "container ${CONTAINER}" "'${st}' (state exitcode) - repair: make fra LAB=${LAB}, then make up LAB=${LAB}"
            return 1
            ;;
    esac
    return 0
}

# ------------------------------------------------------------------------------
# Function: check_database
# Purpose.: Size, usage, spfile, baseline from SQL_OUT; hook messages from the log
# ------------------------------------------------------------------------------
check_database() {
    local want_raw want want_mb limit used recl files pct n type rows="" logs spf spf_found
    want_raw=$(container_env)
    want="${want_raw:-${LAB_FRA_SIZE:-20G}}"
    want_mb=$(to_mb "${want}") || {
        verdict FAIL "LAB_FRA_SIZE" "'${want}' is not <n>M or <n>G"
        want_mb=""
    }
    limit=$(field DEST 2)
    used=$(field DEST 3)
    recl=$(field DEST 4)
    files=$(field DEST 5)
    if [[ -z "${limit}" ]]; then
        verdict FAIL "v\$recovery_file_dest" "no row - no recovery area configured"
    else
        log_info "v\$recovery_file_dest: limit $((limit / 1048576)) MB, used $((used / 1048576)) MB, reclaimable $((recl / 1048576)) MB, ${files} files"
        if [[ -n "${want_mb}" ]]; then
            if ((limit / 1048576 == want_mb)); then
                verdict PASS "db_recovery_file_dest_size" "$((limit / 1048576)) MB = LAB_FRA_SIZE ${want}${want_raw:+ (container)}"
            else
                verdict FAIL "db_recovery_file_dest_size" "$((limit / 1048576)) MB, expected ${want_mb} MB (LAB_FRA_SIZE ${want}); lab_fra.sh raises it to usage + 25 % - read the hook log below"
            fi
        fi
        pct=$((used * 100 / (limit > 0 ? limit : 1)))
        if ((pct < 90)); then
            verdict PASS "recovery area usage" "${pct} % of the size"
        else
            verdict FAIL "recovery area usage" "${pct} % of the size (>= 90 %) - make fra LAB=${LAB}"
        fi
    fi
    while IFS= read -r n; do
        if [[ "${n}" == AREA\|* ]]; then
            type="${n#AREA|}"
            rows="${rows}  ${type}"$'\n'
        fi
    done <<<"${SQL_OUT}"
    if [[ -n "${rows}" ]]; then
        log_info "v\$recovery_area_usage (file_type|% used|% reclaimable|files):"
        printf '%s' "${rows}"
    else
        verdict FAIL "v\$recovery_area_usage" "no rows"
    fi

    logs=$(${COMPOSE} logs "${CONTAINER}" 2>&1 || true)
    if grep -qE 'lab_fra\.sh: db_recovery_file_dest_size = [0-9]+ MB' <<<"${logs}"; then
        verdict PASS "hook log: size set" "$(grep -oE 'db_recovery_file_dest_size = [0-9]+ MB' <<<"${logs}" | tail -n 1)"
    else
        verdict FAIL "hook log: size set" "no 'db_recovery_file_dest_size = <n> MB' line from lab_fra.sh in the container log (hook 80 did not run, or the container was recreated)"
    fi
    if grep -qE 'lab_fra\.sh: (deleted [0-9]+ archived logs|no archived logs to delete|LAB_FRA_PURGE=false)' <<<"${logs}"; then
        verdict PASS "hook log: purge" "$(grep -oE 'deleted [0-9]+ archived logs|no archived logs to delete|LAB_FRA_PURGE=false' <<<"${logs}" | tail -n 1)"
    else
        verdict FAIL "hook log: purge" "no 'deleted N archived logs' line from lab_fra.sh in the container log"
    fi
    if grep -qE 'lab_fra\.sh: (archived logs not listed|RMAN delete .* failed|ALTER SYSTEM SET .* failed)' <<<"${logs}"; then
        verdict FAIL "hook log: warnings" "lab_fra.sh reported a WARN - read: ${COMPOSE} logs ${CONTAINER}"
    else
        verdict PASS "hook log: warnings" "none from lab_fra.sh"
    fi

    spf=""
    while IFS= read -r n; do
        if [[ "${n}" == PARAM\|spfile\|* ]]; then spf="${n#PARAM|spfile|}"; fi
    done <<<"${SQL_OUT}"
    # shellcheck disable=SC2016  # expands inside the container
    spf_found=$(${COMPOSE} exec "${CONTAINER}" bash -c 'b="${ORACLE_BASE:-/opt/oracle}"; find "${b}/dbconfig" "${b}/oradata" -name "spfile*.ora" 2>/dev/null' 2>/dev/null || true)
    if [[ -n "${spf}" && -n "${spf_found}" ]]; then
        verdict PASS "spfile" "instance uses ${spf}; offline repair finds ${spf_found%%$'\n'*}"
    elif [[ -z "${spf}" ]]; then
        verdict FAIL "spfile" "instance runs on a pfile - ALTER SYSTEM ... SCOPE=BOTH and the offline repair need an spfile"
    else
        verdict FAIL "spfile" "instance uses ${spf}, but no spfile*.ora below dbconfig or oradata - make fra LAB=${LAB} (offline) cannot start it"
    fi

    n=$(field DB 1)
    if [[ "${n}" == "ARCHIVELOG" ]]; then
        verdict PASS "log mode" "ARCHIVELOG, flashback $(field DB 2)"
    else
        verdict FAIL "log mode" "'${n:-unknown}', expected ARCHIVELOG"
    fi
    if [[ -n "$(field RP 1)" ]]; then
        verdict PASS "restore point LAB_BASELINE" "present, guaranteed $(field RP 2)"
    else
        verdict FAIL "restore point LAB_BASELINE" "missing - hook 90 did not create it; make reset LAB=${LAB} would fail"
    fi
}

# ------------------------------------------------------------------------------
# Function: rollback_full
# Purpose.: EXIT trap of --simulate-full: size back, lab_fra.sh online (purge)
# ------------------------------------------------------------------------------
rollback_full() {
    [[ "${ROLLBACK_PENDING}" == "TRUE" ]] || return 0
    ROLLBACK_PENDING="FALSE"
    log_info "rollback: db_recovery_file_dest_size = ${ORIG_MB}M, then lab_fra.sh (purge of the archived logs)"
    if printf 'WHENEVER SQLERROR EXIT FAILURE\nALTER SYSTEM SET db_recovery_file_dest_size = %sM SCOPE=BOTH;\nEXIT\n' "${ORIG_MB}" | sql_run >/dev/null &&
        ${COMPOSE} exec -i "${CONTAINER}" bash /opt/oracle/common/scripts/lab_fra.sh /opt/oracle/oradata/fra; then
        log_info "rollback done"
    else
        log_warn "rollback FAILED - the area may still be full. Not done by this script; run: make down LAB=${LAB}, make fra LAB=${LAB}, make up LAB=${LAB}"
    fi
}

# ------------------------------------------------------------------------------
# Function: simulate_full
# Purpose.: Size = usage, log switches until the area is full, rollback via trap
# ------------------------------------------------------------------------------
simulate_full() {
    local limit used used_mb i out reply full="FALSE"
    limit=$(field DEST 2)
    used=$(field DEST 3)
    [[ -n "${limit}" ]] || die "no recovery area - nothing to simulate"
    ORIG_MB=$((limit / 1048576))
    used_mb=$(((used + 1048575) / 1048576))
    ((used_mb >= 1)) || used_mb=1
    echo "This changes the running database ${CONTAINER}: db_recovery_file_dest_size ${ORIG_MB}M -> ${used_mb}M,"
    if [[ "${HOLD}" == "TRUE" ]]; then
        echo "then up to ${MAX_SWITCH} log switches until ORA-19809 / area full. NO rollback: lab ${LAB} stays with a full"
        echo "recovery area (the database may stop) until you run: make fra LAB=${LAB}"
    else
        echo "then up to ${MAX_SWITCH} log switches until ORA-19809 / area full. Rollback follows automatically."
    fi
    if [[ "${ASSUME_YES}" != "TRUE" ]]; then
        [[ -t 0 ]] || die "no terminal for the question - use --yes" 2
        read -r -p "Continue? [y/N] " reply
        case "${reply}" in
            y | Y | yes) ;;
            *) die "aborted - nothing changed" 1 ;;
        esac
    fi
    ROLLBACK_PENDING="TRUE"
    trap rollback_full EXIT
    printf 'WHENEVER SQLERROR EXIT FAILURE\nALTER SYSTEM SET db_recovery_file_dest_size = %sM SCOPE=BOTH;\nEXIT\n' "${used_mb}" | sql_run >/dev/null ||
        die "could not set the size - nothing to simulate (rollback runs)"
    for ((i = 1; i <= MAX_SWITCH; i++)); do
        out=$(sql_run 2>&1 <<'SQL' || true
SET HEADING OFF FEEDBACK OFF PAGESIZE 0
ALTER SYSTEM SWITCH LOGFILE;
SELECT 'FULL|' || CASE WHEN space_used >= space_limit THEN 'yes' ELSE 'no' END FROM v$recovery_file_dest;
EXIT
SQL
        )
        if [[ "${out}" == *ORA-19809* || "${out}" == *ORA-00257* || "${out}" == *ORA-16038* || "${out}" == *"FULL|yes"* ]]; then
            full="TRUE"
            break
        fi
    done
    if [[ "${full}" == "TRUE" && "${HOLD}" == "TRUE" ]]; then
        ROLLBACK_PENDING="FALSE"
        log_info "area full after ${i} log switches (limit ${used_mb} MB), left full on purpose"
        verdict PASS "hold-full: area is full and stays full" "lab ${LAB}, size ${used_mb} MB (was ${ORIG_MB} MB)"
        echo "Clean up: make fra LAB=${LAB}  (database down or container exited: make down LAB=${LAB}, make fra LAB=${LAB}, make up LAB=${LAB})"
        return 0
    fi
    if [[ "${full}" == "TRUE" ]]; then
        log_info "area full after ${i} log switches (limit ${used_mb} MB)"
        verdict PASS "simulate-full: area reaches the limit" "after ${i} switches"
    else
        verdict FAIL "simulate-full: area reaches the limit" "not full after ${MAX_SWITCH} switches - archived logs may be deleted by something else$([[ "${HOLD}" == "TRUE" ]] && echo " (nothing to hold, rolled back)")"
    fi
    echo "For the offline repair test stop the container yourself (${COMPOSE} stop ${CONTAINER}) - this script rolls back now."
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -l | --lab) LAB="${2:?missing value for $1}"; shift 2 ;;
            -b | --db) DB="${2:?missing value for $1}"; shift 2 ;;
            --simulate-full) SIMULATE="TRUE"; shift ;;
            --hold-full) SIMULATE="TRUE"; HOLD="TRUE"; shift ;;
            -y | --yes) ASSUME_YES="TRUE"; shift ;;
            -d | --dry-run) DRY_RUN="TRUE"; shift ;;
            -h | --help) usage; exit 0 ;;
            *)
                echo "ERROR: unknown option $1" >&2
                usage >&2
                exit 2
                ;;
        esac
    done
    [[ -n "${LAB}" ]] || die "--lab missing" 2
    [[ "${LAB}" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "--lab '${LAB}' not a lab name" 2
    [[ "${DB}" =~ ^[a-z0-9]+$ ]] || die "--db '${DB}' not a service name" 2
    [[ "${MAX_SWITCH}" =~ ^[1-9][0-9]*$ ]] || die "LAB_FRA_CHECK_MAX_SWITCH='${MAX_SWITCH}' not a number" 2
}

main() {
    parse_args "$@"
    CONTAINER="${LAB}-${DB}"
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would check ${CONTAINER} (container state, recovery area size and usage, hook log, spfile, baseline)"
        if [[ "${HOLD}" == "TRUE" ]]; then
            log_info "DRY-RUN: --hold-full would set the size to the usage, switch logs up to ${MAX_SWITCH} times, NOT roll back (clean-up: make fra LAB=${LAB})"
        elif [[ "${SIMULATE}" == "TRUE" ]]; then
            log_info "DRY-RUN: --simulate-full would set the size to the usage, switch logs up to ${MAX_SWITCH} times, roll back"
        fi
        exit 0
    fi
    if check_container; then
        if query_state; then
            check_database
            if [[ "${SIMULATE}" == "TRUE" ]]; then simulate_full; fi
        else
            verdict FAIL "sqlplus in ${CONTAINER}" "no result - database not open? make fra LAB=${LAB}"
        fi
    else
        verdict SKIP "database checks" "container ${CONTAINER} not usable, see above"
        if [[ "${SIMULATE}" == "TRUE" ]]; then verdict SKIP "simulate-full" "needs a running, open database"; fi
    fi
    echo "${PASS} PASS, ${FAIL} FAIL, ${SKIP} SKIP"
    [[ "${FAIL}" == 0 && "${SKIP}" == 0 ]]
}

main "$@"
# --- EOF ----------------------------------------------------------------------
