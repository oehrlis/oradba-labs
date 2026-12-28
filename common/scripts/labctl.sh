#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: labctl.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-03
# Version....: 0.3.0
# Purpose....: Lab lifecycle behind the Makefile: list, up, down, reset,
#              rebuild, status, connect, verify, snapshot for labs/<name>.
# Notes......: - Thin wrapper around docker compose (podman later, COMPOSE=).
#                The image does the database work: create or start, setup/
#                and startup/ hooks (Oracle container pattern, E8).
#              - Storage (E9): LAB_STORAGE=bind -> <LAB_DATA_BASE>/<lab>/<db>
#                (volume: not supported yet, M5). Sets the DB*_DATA variables
#                used in compose.yml.
#              - reset = FLASHBACK DATABASE to LAB_BASELINE (created by the
#                startup hook 90_lab_baseline.sh), then RMAN deletes the
#                archived logs of orphaned incarnations; rebuild = data gone,
#                new.
#              - wait_ready aborts on a failed start: the image reports
#                'WAS NOT SUCCESSFUL', or existing data is not healthy after
#                START_TIMEOUT. A first start (image creates the database,
#                unhealthy during 19c dbca) waits up to READY_TIMEOUT.
#              - Passwords never go to argv: sqlplus reads them from stdin.
#              - LAB_RESET=copy in lab.env (tde26): no restore point. 'golden' stops
#                the containers cleanly and saves oradata + dbconfig with a
#                one-off container (lab_copy.sh), 'reset' stops them, asks, puts
#                the copy back and starts again. Only labs with LAB_RESET=copy.
#              - snapshot = up -> verify -> labs/<lab>/hooks/snapshot.sh -> down
#                with purge -> cleanup checks -> remove lab.env; the purge runs
#                in an EXIT trap, also after a failure or Ctrl-C. Only for labs
#                with LAB_BASELINE=none in lab.env (single-use labs).
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
# CHANGE LOG:
# 2026-11-13  oes  Initial release                                    0.1.0
# 2026-11-13  oes  Mechanics per E8-E11: no own setup layer, storage  0.2.0
# 2026-11-23  oes  reset deletes archived logs of orphan incarnations 0.2.1
# 2026-11-23  oes  wait_ready: start vs create, abort with alert log 0.2.2
# 2026-11-25  oes  snapshot (dict26/dict19): up, hook, purge, checks   0.3.0
# 2026-12-03  oes  only db19/db26 containers (app simulator ignored)  0.3.1
# 2026-12-11  oes  db19 Oracle layout (DB19_ORADATA, oradba-docker)  0.3.2
# 2026-12-14  oes  VERSION from the VERSION file, header = release    0.3.0
# 2026-12-28  oes  LAB_RESET=copy: golden + reset by cold copy (tde26)
# ------------------------------------------------------------------------------

# ------------------------------------------------------------------------------
# Default Values
# ------------------------------------------------------------------------------
set -euo pipefail
SCRIPT_NAME=$(basename "$0")
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
LABS_DIR="${REPO_ROOT}/labs"
# release version from the one source (VERSION in the repo root, Makefile version-check)
VERSION="$(cat "${REPO_ROOT}/VERSION" 2>/dev/null || echo "unknown - VERSION file missing")"
DRY_RUN=${DRY_RUN:-"FALSE"}
case "${DRY_RUN}" in
    [Tt][Rr][Uu][Ee] | 1 | [Yy][Ee][Ss]) DRY_RUN="TRUE" ;;
    [Ff][Aa][Ll][Ss][Ee] | 0 | [Nn][Oo] | "") DRY_RUN="FALSE" ;;
    *)
        echo "ERROR: DRY_RUN=${DRY_RUN} - use TRUE|1|yes or FALSE|0|no" >&2
        exit 1
        ;;
esac
PURGE=${PURGE:-"0"}
ASSUME_YES="FALSE"
SNAP_LAB="" SNAP_DIR="" SNAP_OUT="" SNAP_UP_S=0 SNAP_SNAP_S=0 SNAP_DOWN_S=0
COMPOSE=${COMPOSE:-"docker"}
RESTORE_POINT="LAB_BASELINE"
READY_TIMEOUT=${READY_TIMEOUT:-3600} # first 19c start runs dbca
# existing data: a start is healthy after 11-61 s; 300 s = image StartPeriod
START_TIMEOUT=${START_TIMEOUT:-300}
CREATING="" # services whose image creates the database (set by cmd_up)
# In-container prefix for a local SYSDBA login: ORACLE_SID from the image environment (Free sets it) or from the
# running ora_pmon_<SID> process (the EE images export it only inside their start script) - docs/setup-contract.md
# shellcheck disable=SC2016  # expands inside the container
SID_ENV='export ORAENV_ASK=NO ORACLE_SID="${ORACLE_SID:-$(ps -eo args= | sed -n "s/^ora_pmon_//p" | head -n 1)}";'

log_info() { echo "$(date '+%Y-%m-%d %H:%M:%S') INFO  $*"; }
log_warn() { echo "$(date '+%Y-%m-%d %H:%M:%S') WARN  $*" >&2; }
log_error() { echo "$(date '+%Y-%m-%d %H:%M:%S') ERROR $*" >&2; }
die() {
    log_error "$*"
    exit 1
}

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} <command> [LAB] [DB] [OPTIONS]

  Lab lifecycle for oradba-labs (${VERSION}).

Commands:
  list                 List all labs
  up <lab>             Start the lab, wait until healthy + baseline, verify
  down <lab>           Remove the containers (data stays; --purge removes it)
  reset <lab>          Flash all lab databases back to ${RESTORE_POINT}
                       (LAB_RESET=copy labs: put the saved data directory back, asks first)
  golden <lab>         LAB_RESET=copy labs: stop cleanly, save the finished data directory, start again
  rebuild <lab>        Remove containers and data, start again (new databases)
  status <lab>         Containers, health, restore points, storage
  fra <lab>            Recovery area: fixed size, purge archived logs (also when the
                       database does not start because the area is full)
  connect <lab> [db]   sqlplus / as sysdba into a lab database (db19|db26)
  verify <lab>         Checks and connect strings
  snapshot <lab>       Single-use dictionary lab: up, hooks/snapshot.sh, down --purge,
                       cleanup checks (output dir: OUT=, default under \${TMPDIR})

Options:
  -h, --help           Show this help and exit
  -d, --dry-run        Show what would be done, change nothing
      --purge|--delete down: remove the data as well (same as PURGE=1)
  -y, --yes            No question before a copy reset (reset of a LAB_RESET=copy lab)

Environment:
  COMPOSE=docker (podman: untested, see docs/runtime-check.md), PURGE=1, DRY_RUN=TRUE
  READY_TIMEOUT=${READY_TIMEOUT} (first start), START_TIMEOUT=${START_TIMEOUT} (existing data)

EOF
}

run() {
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: $*"
    else
        "$@"
    fi
}

# ------------------------------------------------------------------------------
# Function: lab_dir
# Purpose.: Resolve and validate the directory of a lab
# Output..: absolute lab directory
# ------------------------------------------------------------------------------
lab_dir() {
    local lab="${1:-}"
    [[ -n "${lab}" ]] || die "no lab given - use: make <cmd> LAB=<name> (make list shows all)"
    [[ -f "${LABS_DIR}/${lab}/compose.yml" ]] || die "unknown lab '${lab}' - make list shows all labs"
    echo "${LABS_DIR}/${lab}"
}

gen_password() {
    printf 'Lab%s9x' "$(openssl rand -hex 7)"
}

# ------------------------------------------------------------------------------
# Function: ensure_env
# Purpose.: Create lab.env from lab.env.example (CHANGE_ME -> generated
#           password). An existing lab.env is never changed - keys missing in
#           it are appended from the example and named.
# Depends.: openssl
# ------------------------------------------------------------------------------
ensure_env() {
    local dir env example line key added=""
    dir=$(lab_dir "$1")
    env="${dir}/lab.env"
    example="${dir}/lab.env.example"
    [[ -f "${example}" ]] || die "missing ${example}"
    if [[ -f "${env}" ]] && grep -qE '^[A-Za-z0-9_]+=CHANGE_ME' "${env}"; then
        die "${env} still contains CHANGE_ME - set the passwords or delete the file"
    fi
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would create or complete ${env}"
        return 0
    fi
    if [[ ! -f "${env}" ]]; then
        (umask 077 && : >"${env}")
        log_info "creating ${env} with generated passwords (mode 600, git-ignored)"
    fi
    while IFS= read -r line || [[ -n "${line}" ]]; do
        [[ "${line}" =~ ^([A-Za-z0-9_]+)= ]] || continue
        key="${BASH_REMATCH[1]}"
        grep -qE "^${key}=" "${env}" && continue
        [[ "${line}" == *=CHANGE_ME* ]] && line="${key}=$(gen_password)"
        printf '%s\n' "${line}" >>"${env}"
        added+=" ${key}"
    done <"${example}"
    if [[ -n "${added}" ]]; then
        log_info "lab.env: added${added} (existing values unchanged)"
    fi
}

# ------------------------------------------------------------------------------
# Function: env_value
# Purpose.: Read one key from lab.env (no sourcing - values are not executed)
# Output..: value, a leading '~' expanded to $HOME
# ------------------------------------------------------------------------------
env_value() {
    local dir value
    dir=$(lab_dir "$1")
    value=$(grep -E "^$2=" "${dir}/lab.env" | tail -1 || true)
    value="${value#*=}"
    if [[ "${value}" == "~"* ]]; then
        value="${HOME}${value#\~}"
    fi
    printf '%s' "${value}"
}

# ------------------------------------------------------------------------------
# Function: storage_env
# Purpose.: Export the storage variables compose.yml uses (E9) and create the
#           host directories for bind mounts
# ------------------------------------------------------------------------------
storage_env() {
    local lab="$1" storage base
    storage=$(env_value "${lab}" LAB_STORAGE)
    base=$(env_value "${lab}" LAB_DATA_BASE)
    storage="${storage:-bind}"
    base="${base:-${HOME}/oradba-labs-data}/${lab}"
    export LAB_DATA_DIR="${base}"
    export LAB_SHARED="${base}/shared" DB19_LOGS="${base}/db19/logs" DB26_LOGS="${base}/db26/logs"
    export DB26B_LOGS="${base}/db26b/logs"
    case "${storage}" in
        bind)
            # DB19_DATA: trivadis/ora_db layout (/u01), DB19_ORADATA: Oracle layout (oradba-docker)
            export DB19_DATA="${base}/db19/u01" DB19_ORADATA="${base}/db19/oradata"
            export DB26_ORADATA="${base}/db26/oradata"
            export DB26_DBCONFIG="${base}/db26/dbconfig" LAB_VOLOPT=""
            # second database container (profile dev, tde26): own directories
            export DB26B_ORADATA="${base}/db26b/oradata" DB26B_DBCONFIG="${base}/db26b/dbconfig"
            ;;
        volume)
            # Decision 2026-11-13: bind only for now. A nocopy volume is owned by root (oracle
            # cannot write), without nocopy the Free image's prebuilt DB is copied in and the
            # setup hooks are skipped. Comes back with Podman / cloud hosts (M5).
            die "LAB_STORAGE=volume is not supported yet - use bind (see docs/architecture.md, E9)"
            ;;
        *) die "LAB_STORAGE=${storage} in lab.env - use bind or volume" ;;
    esac
    export LAB_STORAGE="${storage}"
    if [[ "${DRY_RUN}" != "TRUE" ]]; then
        mkdir -p "${LAB_SHARED}/dpdump" "${DB19_LOGS}" "${DB26_LOGS}"
        if [[ "${storage}" == "bind" ]]; then
            mkdir -p "${DB19_DATA}" "${DB19_ORADATA}" "${DB26_ORADATA}" "${DB26_DBCONFIG}"
            if grep -q 'DB26B_' "$(lab_dir "${lab}")/compose.yml"; then
                mkdir -p "${DB26B_LOGS}" "${DB26B_ORADATA}" "${DB26B_DBCONFIG}"
            fi
        fi
    fi
}

compose() {
    local lab="$1" dir
    shift
    dir=$(lab_dir "${lab}")
    storage_env "${lab}"
    ${COMPOSE} compose --project-name "oradba-labs-${lab}" --project-directory "${dir}" \
        --env-file "${dir}/lab.env" -f "${dir}/compose.yml" "$@"
}

# ------------------------------------------------------------------------------
# Function: containers
# Purpose.: Database containers of a lab (compose project label, service
#           db19|db26), one per line. Other services (audit26 app simulator,
#           profile 'app') have no database: no healthcheck, no restore point,
#           no sqlplus - wait, reset, status and connect leave them out
# ------------------------------------------------------------------------------
containers() {
    local name svc
    ${COMPOSE} ps -a --filter "label=com.docker.compose.project=oradba-labs-$1" \
        --format '{{.Names}} {{.Label "com.docker.compose.service"}}' | sort |
        while read -r name svc; do
            if is_db_service "${svc}"; then echo "${name}"; fi
        done
}

# ------------------------------------------------------------------------------
# Function: is_db_service
# Purpose.: True for a compose service that runs a database (db19, db26)
# ------------------------------------------------------------------------------
is_db_service() {
    case "$1" in
        db19 | db26 | db26b) return 0 ;;
        *) return 1 ;;
    esac
}

sql_sysdba() {
    # shellcheck disable=SC2016  # expands inside the container
    ${COMPOSE} exec -i "$1" bash -c "${SID_ENV}"' "${ORACLE_HOME}/bin/sqlplus" -s -L / as sysdba'
}

has_baseline() {
    local n
    # shellcheck disable=SC2016  # v$restore_point is SQL, not a shell variable
    n=$(printf 'SET HEADING OFF FEEDBACK OFF\nSELECT COUNT(*) FROM v$restore_point WHERE name = '\''%s'\'';\n' \
        "${RESTORE_POINT}" | sql_sysdba "$1" 2>/dev/null | tr -d '[:space:]' || true)
    [[ "${n}" == "1" ]]
}

# ------------------------------------------------------------------------------
# Function: no_baseline
# Purpose.: Single-use labs (LAB_BASELINE=none in lab.env) have no restore point
# ------------------------------------------------------------------------------
no_baseline() {
    [[ "$(env_value "$1" LAB_BASELINE)" == "none" ]]
}

# ------------------------------------------------------------------------------
# Function: data_exists
# Purpose.: Does the bind directory of a service hold a database? Same test as
#           the image uses to choose between start and create:
#           ora_db: oradata/<SID>/, Free/Oracle images: oradata/.<SID>.created
# ------------------------------------------------------------------------------
data_exists() {
    case "$1" in
        db19) compgen -G "${DB19_DATA}/oradata/*/" >/dev/null || compgen -G "${DB19_ORADATA}/.*.created" >/dev/null ;;
        db26) compgen -G "${DB26_ORADATA}/.*.created" >/dev/null ;;
        db26b) compgen -G "${DB26B_ORADATA}/.*.created" >/dev/null ;;
        *)
            log_warn "no data check for service $1 - treated as first start (waits up to ${READY_TIMEOUT}s)"
            return 1
            ;;
    esac
}

# ------------------------------------------------------------------------------
# Function: classify_services
# Purpose.: Before 'compose up': name per service whether the image starts
#           existing data or creates the database; sets CREATING
# ------------------------------------------------------------------------------
classify_services() {
    local lab="$1" svc
    CREATING=""
    for svc in $(compose "${lab}" config --services); do
        if ! is_db_service "${svc}"; then
            log_info "${lab}-${svc}: no database service - started by compose, not waited for"
            continue
        fi
        # 'make up' again during dbca: oradata/<SID>/ exists already, the database does not
        if ${COMPOSE} exec "${lab}-${svc}" pgrep -f dbca >/dev/null 2>&1; then
            CREATING+=" ${svc}"
            log_info "${lab}-${svc}: dbca running - the image is still creating the database"
        elif data_exists "${svc}"; then
            log_info "${lab}-${svc}: existing data - starting the database (abort if not healthy after ${START_TIMEOUT}s)"
        else
            CREATING+=" ${svc}"
            log_info "${lab}-${svc}: empty data directory - the image creates the database (19c dbca about 15 min, Free about 2-3 min)"
        fi
    done
}

# ------------------------------------------------------------------------------
# Function: alert_tail
# Purpose.: Last 20 lines of the alert log, read in the container (the image
#           tails it to the container log only once its start script is done -
#           a start hanging in OPEN never gets there); fallback: container log
# ------------------------------------------------------------------------------
alert_tail() {
    local c="$1"
    # shellcheck disable=SC2016  # expands inside the container
    ${COMPOSE} exec "${c}" bash -c 'b=$("${ORACLE_HOME}/bin/orabase"); f=$(ls -t "${b}"/diag/rdbms/*/*/trace/alert_*.log 2>/dev/null | head -1); [ -n "${f}" ] || exit 1; echo "--- ${f}"; tail -n 20 "${f}"' 2>/dev/null ||
        {
            echo "--- no alert log readable, container log:"
            ${COMPOSE} logs --tail 20 "${c}" 2>&1 || true
        }
}

# ------------------------------------------------------------------------------
# Function: start_failed
# Purpose.: Report a failed start: reason, alert log tail, where to look next
# ------------------------------------------------------------------------------
start_failed() {
    local lab="$1" c="$2" reason="$3"
    log_error "${c}: ${reason} - last lines of the alert log:"
    alert_tail "${c}" >&2
    log_error "${c}: ORA-19809 / ORA-16038 in it = recovery area full - 'make verify LAB=${lab}' shows its usage" \
        "(database open), else 'make connect LAB=${lab} DB=${c#"${lab}"-}': STARTUP MOUNT (if down)," \
        "SELECT * FROM v\$recovery_area_usage;"
}

# ------------------------------------------------------------------------------
# Function: wait_ready
# Purpose.: Wait until every container is healthy (image healthcheck) and has
#           its LAB_BASELINE (last startup hook - setup and startup are done).
#           Aborts when a container stops, when the image reports a failed
#           setup ('WAS NOT SUCCESSFUL', both images), and - for existing data
#           only - when it is unhealthy or not healthy after START_TIMEOUT.
#           A database being created is unhealthy during 19c dbca (StartPeriod
#           300 s, 3 x 60 s checks): only READY_TIMEOUT applies there.
# ------------------------------------------------------------------------------
wait_ready() {
    local lab="$1" c svc state health started log waited=0 pending mode
    [[ "${DRY_RUN}" == "TRUE" ]] && return 0
    while true; do
        pending=""
        for c in $(containers "${lab}"); do
            svc="${c#"${lab}"-}"
            mode="existing data"
            [[ " ${CREATING} " == *" ${svc} "* ]] && mode="creating database"
            state=$(${COMPOSE} inspect --format '{{.State.Status}}' "${c}")
            if [[ "${state}" != "running" ]]; then
                log_error "${c} is ${state} - last log lines:"
                ${COMPOSE} logs --tail 30 "${c}" >&2 || true
                return 1
            fi
            health=$(${COMPOSE} inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${c}")
            if [[ "${health}" == "healthy" ]]; then
                no_baseline "${lab}" || has_baseline "${c}" || pending+=" ${c}(no ${RESTORE_POINT} yet)"
                continue
            fi
            started=$(${COMPOSE} inspect --format '{{.State.StartedAt}}' "${c}")
            log=$(${COMPOSE} logs --since "${started}" "${c}" 2>&1 || true)
            if [[ "${log}" == *"WAS NOT SUCCESSFUL"* ]]; then
                start_failed "${lab}" "${c}" "the image reports: database setup was not successful"
                return 1
            fi
            if [[ "${mode}" == "existing data" ]]; then
                if [[ "${health}" == "unhealthy" ]]; then
                    start_failed "${lab}" "${c}" "unhealthy with existing data (${waited}s)"
                    return 1
                fi
                if ((waited >= START_TIMEOUT)); then
                    start_failed "${lab}" "${c}" "not healthy ${waited}s after start with existing data (START_TIMEOUT=${START_TIMEOUT})"
                    return 1
                fi
            fi
            pending+=" ${c}(${health:-no healthcheck}, ${mode})"
        done
        [[ -z "${pending}" ]] && return 0
        if ((waited >= READY_TIMEOUT)); then
            log_error "timeout after ${waited}s, not ready:${pending}"
            return 1
        fi
        if ((waited % 60 == 0)); then
            log_info "waiting for${pending} (${waited}s)"
        fi
        sleep 10
        waited=$((waited + 10))
    done
}

# ------------------------------------------------------------------------------
# Function: flashback
# Purpose.: Flash one database back to LAB_BASELINE and open all PDBs
# ------------------------------------------------------------------------------
flashback() {
    local c="$1"
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would flash ${c} back to ${RESTORE_POINT}"
        return 0
    fi
    has_baseline "${c}" || die "${c}: no restore point ${RESTORE_POINT} - 'make rebuild LAB=...' creates a new lab"
    log_info "${c}: flashback database to ${RESTORE_POINT}"
    sql_sysdba "${c}" <<EOF
WHENEVER SQLERROR EXIT FAILURE
SHUTDOWN IMMEDIATE
STARTUP MOUNT
FLASHBACK DATABASE TO RESTORE POINT ${RESTORE_POINT};
ALTER DATABASE OPEN RESETLOGS;
ALTER PLUGGABLE DATABASE ALL OPEN;
EOF
    purge_orphan_archivelogs "${c}"
}

# ------------------------------------------------------------------------------
# Function: purge_orphan_archivelogs
# Purpose.: Delete the archived logs of every incarnation except the one of
#           LAB_BASELINE and the current one. Each reset opens a new incarnation;
#           without backups none of the old logs is reclaimable, so the recovery
#           area fills up (ORA-19809 / ORA-16038 at the next start). A flashback
#           to LAB_BASELINE needs only the logs of its own incarnation.
#           A failure is a WARN - the reset itself worked.
# ------------------------------------------------------------------------------
purge_orphan_archivelogs() {
    local c="$1" cmds n
    # shellcheck disable=SC2016  # v$ views are SQL, not shell variables
    cmds=$(sql_sysdba "${c}" <<EOF
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 500 TRIMSPOOL ON
SELECT 'DELETE NOPROMPT ARCHIVELOG ''' || a.name || ''';'
  FROM v\$archived_log a
  JOIN v\$database_incarnation i ON i.resetlogs_id = a.resetlogs_id
 WHERE a.deleted = 'NO' AND a.name IS NOT NULL
   AND i.status <> 'CURRENT'
   AND i.incarnation# NOT IN (SELECT database_incarnation# FROM v\$restore_point
                               WHERE name = '${RESTORE_POINT}');
EOF
    ) || {
        log_warn "${c}: archived logs of old incarnations not listed - recovery area not purged"
        return 0
    }
    n=$(grep -c '^DELETE NOPROMPT' <<<"${cmds}" || true)
    if ((n == 0)); then
        log_info "${c}: no archived logs of old incarnations"
        return 0
    fi
    # shellcheck disable=SC2016  # expands inside the container
    if grep '^DELETE NOPROMPT' <<<"${cmds}" |
        ${COMPOSE} exec -i "${c}" bash -c "${SID_ENV}"' "${ORACLE_HOME}/bin/rman" target / >/dev/null'; then
        log_info "${c}: deleted ${n} archived logs of old incarnations (recovery area)"
    else
        log_warn "${c}: RMAN delete of ${n} archived logs of old incarnations failed - check v\$recovery_area_usage"
    fi
}

# ------------------------------------------------------------------------------
# Function: purge_data
# Purpose.: Remove the data of a lab - named volumes or the bind directory.
#           Only ever below <LAB_DATA_BASE>/<lab>.
# ------------------------------------------------------------------------------
purge_data() {
    local lab="$1"
    storage_env "${lab}"
    log_warn "removing containers AND data of ${lab} (${LAB_STORAGE}: ${LAB_DATA_DIR})"
    run compose "${lab}" down --volumes --remove-orphans
    if [[ "${LAB_DATA_DIR}" == */"${lab}" && -d "${LAB_DATA_DIR}" ]]; then
        run rm -rf "${LAB_DATA_DIR}"
    fi
}

# ------------------------------------------------------------------------------
# Commands
# ------------------------------------------------------------------------------
cmd_list() {
    local d name desc
    printf '%s\n' "LAB DESCRIPTION"
    for d in "${LABS_DIR}"/*/; do
        name=$(basename "${d}")
        [[ -f "${d}/compose.yml" ]] || continue
        desc=$(sed -n '1s/^# *[^ ]* *- *//p' "${d}/README.md" 2>/dev/null || true)
        printf '%s %s\n' "${name}" "${desc:-?}"
    done
}

# ------------------------------------------------------------------------------
# Function: fra_service
# Purpose.: common/scripts/lab_fra.sh for one database service: in the running
#           container (database open), else in a one-off container of the same
#           image with the same mounts (--offline: STARTUP MOUNT, repair,
#           SHUTDOWN) - the way out of a full recovery area, where the
#           instance cannot open and no startup hook ever runs.
#           Only the Oracle-contract service db26 (docs/setup-contract.md).
# ------------------------------------------------------------------------------
fra_service() {
    local lab="$1" svc="$2" c running
    if [[ "${svc}" != "db26" ]]; then
        log_info "${lab}-${svc}: recovery area not handled here (trivadis image, until the M2 switch)"
        return 0
    fi
    if ! data_exists "${svc}"; then
        log_info "${lab}-${svc}: no database yet - nothing to repair"
        return 0
    fi
    c="${lab}-${svc}"
    running=$(${COMPOSE} inspect -f '{{.State.Running}}' "${c}" 2>/dev/null || true)
    if [[ "${running}" == "true" ]]; then
        log_info "${c}: recovery area (database open)"
        run ${COMPOSE} exec -i "${c}" bash /opt/oracle/common/scripts/lab_fra.sh /opt/oracle/oradata/fra ||
            log_warn "${c}: lab_fra.sh failed - see the output above"
    else
        log_info "${c}: recovery area (database down - one-off container, STARTUP MOUNT)"
        run compose "${lab}" run --rm --no-deps -T --entrypoint bash "${svc}" \
            /opt/oracle/common/scripts/lab_fra.sh --offline /opt/oracle/oradata/fra ||
            log_warn "${c}: offline repair failed - see the output above and the alert log"
    fi
}

# ------------------------------------------------------------------------------
# Function: cmd_fra
# Purpose.: Recovery area of every database service of a lab (make fra LAB=...)
# ------------------------------------------------------------------------------
cmd_fra() {
    local lab="$1" svc
    ensure_env "${lab}"
    storage_env "${lab}"
    if copy_reset_lab "${lab}"; then
        log_info "${lab}: no recovery area handling (LAB_RESET=copy, no restore point, NOARCHIVELOG) - nothing to do"
        return 0
    fi
    for svc in $(compose "${lab}" config --services); do
        if is_db_service "${svc}"; then fra_service "${lab}" "${svc}"; fi
    done
}

# ------------------------------------------------------------------------------
# Function: fra_precheck
# Purpose.: Before 'compose up': a database container that exited with an error
#           on existing data may have stopped on a full recovery area
#           (ORA-19809 / ORA-16038) - repair it offline before the next start.
#           After 'make down' the container is gone and so is the hint:
#           'make fra LAB=...' does it by hand.
# ------------------------------------------------------------------------------
fra_precheck() {
    local lab="$1" svc st
    for svc in $(compose "${lab}" config --services); do
        is_db_service "${svc}" || continue
        st=$(${COMPOSE} inspect -f '{{.State.Status}} {{.State.ExitCode}}' "${lab}-${svc}" 2>/dev/null || true)
        case "${st}" in
            "exited 0" | "") ;;
            exited*)
                log_warn "${lab}-${svc}: last run ended with '${st}' - repairing the recovery area before the start"
                fra_service "${lab}" "${svc}"
                ;;
            *) ;;
        esac
    done
}

cmd_up() {
    local lab="$1"
    ensure_env "${lab}"
    storage_env "${lab}"
    fra_precheck "${lab}"
    classify_services "${lab}"
    log_info "starting lab ${lab}"
    run compose "${lab}" up -d
    log_info "storage: ${LAB_STORAGE} (${LAB_DATA_DIR})"
    wait_ready "${lab}" || die "lab ${lab} did not become ready - 'make status LAB=${lab}', logs under ${LAB_DATA_DIR}"
    cmd_verify "${lab}"
}

cmd_down() {
    local lab="$1" dir
    dir=$(lab_dir "${lab}")
    [[ -f "${dir}/lab.env" ]] || die "no lab.env for ${lab} - nothing to take down"
    storage_env "${lab}"
    if [[ "${PURGE}" == "1" ]]; then
        purge_data "${lab}"
    else
        run compose "${lab}" down --remove-orphans
        log_info "data of ${lab} kept (${LAB_DATA_DIR}) - 'make down LAB=${lab} PURGE=1' removes it"
    fi
}

cmd_rebuild() {
    local lab="$1"
    ensure_env "${lab}"
    purge_data "${lab}"
    cmd_up "${lab}"
}

cmd_reset() {
    local lab="$1" c start list pids=() pid failed=0
    ensure_env "${lab}"
    storage_env "${lab}"
    if copy_reset_lab "${lab}"; then
        cmd_reset_copy "${lab}"
        return 0
    fi
    start=$(date +%s)
    list=$(containers "${lab}")
    [[ -n "${list}" ]] || die "lab ${lab} is not running - 'make up LAB=${lab}'"
    # parallel, but wait per PID: a bare 'wait' returns 0 even if a job failed
    for c in ${list}; do
        flashback "${c}" &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "${pid}" || failed=1
    done
    ((failed == 0)) || die "reset of ${lab} failed - see the sqlplus output above"
    wait_ready "${lab}" || die "lab ${lab} not ready after reset"
    log_info "reset of ${lab} done in $(($(date +%s) - start))s"
    cmd_verify "${lab}"
}

cmd_status() {
    local lab="$1" c
    ensure_env "${lab}"
    compose "${lab}" ps
    log_info "storage: ${LAB_STORAGE} (${LAB_DATA_DIR})"
    for c in $(containers "${lab}"); do
        [[ "$(${COMPOSE} inspect --format '{{.State.Status}}' "${c}")" == "running" ]] || continue
        echo "--- ${c}: restore points"
        # shellcheck disable=SC2016  # v$restore_point is SQL, not a shell variable
        printf 'SET LINESIZE 120 FEEDBACK OFF\nCOLUMN name FORMAT A20\nSELECT name, guarantee_flashback_database gfd, time FROM v$restore_point;\n' |
            sql_sysdba "${c}" || true
    done
}

cmd_connect() {
    local lab="$1" db="${2:-}" c
    if [[ -n "${db}" ]]; then
        c="${lab}-${db}"
    else
        c=$(containers "${lab}" | head -1)
    fi
    if [[ -z "${c}" ]] || ! ${COMPOSE} inspect "${c}" >/dev/null 2>&1; then
        die "no container ${c:-for ${lab}} - running: $(containers "${lab}" | tr '\n' ' ')"
    fi
    # shellcheck disable=SC2016  # expands inside the container
    exec ${COMPOSE} exec -it "${c}" bash -c "${SID_ENV}"' "${ORACLE_HOME}/bin/sqlplus" / as sysdba'
}

cmd_verify() {
    local lab="$1" dir
    dir=$(lab_dir "${lab}")
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would run ${dir}/verify.sh"
        return 0
    fi
    COMPOSE="${COMPOSE}" "${dir}/verify.sh"
}

# ------------------------------------------------------------------------------
# Function: cleanup_checks
# Purpose.: After a purge: is anything of the lab left? Prints PASS/FAIL per check
# Returns.: 0 everything gone, 1 otherwise. Images are cached on purpose.
# ------------------------------------------------------------------------------
cleanup_checks() {
    local lab="$1" dir="$2" out n failed=0 label
    label="label=com.docker.compose.project=oradba-labs-${lab}"
    check() { # name, leftover (empty = PASS)
        if [[ -z "$2" ]]; then
            log_info "cleanup PASS  $1"
        else
            log_error "cleanup FAIL  $1: $(tr '\n' ' ' <<<"$2")"
            failed=1
        fi
    }
    out=""
    [[ -e "${LAB_DATA_DIR}" ]] && out="${LAB_DATA_DIR}"
    check "data directory gone" "${out}"
    check "no container (compose label)" "$(${COMPOSE} ps -a --filter "${label}" --format '{{.Names}}')"
    check "no container (name ${lab}-*)" "$(${COMPOSE} ps -a --filter "name=^${lab}-" --format '{{.Names}}')"
    check "no volume" "$(${COMPOSE} volume ls -q --filter "${label}")"
    check "no network" "$(${COMPOSE} network ls -q --filter "${label}")"
    out=""
    [[ -e "${dir}/lab.env" ]] && out="${dir}/lab.env"
    check "lab.env removed" "${out}"
    n=$(find "${LAB_DATA_DIR%/*}" -maxdepth 1 -name "${lab}*" 2>/dev/null | head -5)
    check "nothing named ${lab}* below ${LAB_DATA_DIR%/*}" "${n}"
    return "${failed}"
}

# ------------------------------------------------------------------------------
# Function: snapshot_exit
# Purpose.: EXIT trap of cmd_snapshot: purge, cleanup checks, remove lab.env,
#           add timings and the cleanup result to lab-meta.json. Never skipped.
# ------------------------------------------------------------------------------
snapshot_exit() {
    local rc=$? cleanup="PASS" dir="${SNAP_DIR}" lab="${SNAP_LAB}" down_start
    trap - EXIT
    set +e
    down_start=$(date +%s)
    log_info "snapshot ${lab}: purge (exit code so far ${rc})"
    PURGE=1 purge_data "${lab}"
    SNAP_DOWN_S=$(($(date +%s) - down_start))
    # lab.env holds only generated throw-away passwords - regenerated by the next run
    rm -f "${dir}/lab.env"
    cleanup_checks "${lab}" "${dir}" || cleanup="FAIL"
    if [[ -f "${SNAP_OUT}/lab-meta.json" ]]; then
        python3 -I - "${SNAP_OUT}/lab-meta.json" "${cleanup}" "${SNAP_UP_S}" "${SNAP_SNAP_S}" "${SNAP_DOWN_S}" <<'PY'
import json, sys
p, cleanup, up, snap, down = sys.argv[1:6]
m = json.load(open(p))
m["measured"].update({"up_s": int(up), "snapshot_s": int(snap), "down_s": int(down)})
m["cleanup"] = cleanup
json.dump(m, open(p, "w"), indent=2)
open(p, "a").write("\n")
PY
    fi
    if [[ "${cleanup}" == "FAIL" ]]; then
        log_error "snapshot ${lab}: cleanup FAILED - something is left, see FAIL lines above"
        exit 1
    fi
    exit "${rc}"
}

# ------------------------------------------------------------------------------
# Function: cmd_snapshot
# Purpose.: up -> verify -> hooks/snapshot.sh -> purge -> cleanup checks
# ------------------------------------------------------------------------------
cmd_snapshot() {
    local lab="$1" dir t0 leftover
    dir=$(lab_dir "${lab}")
    [[ -x "${dir}/hooks/snapshot.sh" ]] || die "lab ${lab} has no hooks/snapshot.sh - not a snapshot lab"
    SNAP_OUT="${OUT:-${TMPDIR:-/tmp}/oradba-labs-snapshots/${lab}-$(date +%Y%m%d-%H%M%S)}"
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: up ${lab}, run ${dir}/hooks/snapshot.sh into ${SNAP_OUT}, purge, cleanup checks, remove lab.env"
        return 0
    fi
    ensure_env "${lab}"
    no_baseline "${lab}" || die "${dir}/lab.env: LAB_BASELINE=none missing - snapshot is for single-use labs only"
    # a snapshot lab is single-use: refuse to run over leftovers (they would be purged without a look)
    leftover="$(env_value "${lab}" LAB_DATA_BASE)"
    leftover="${leftover:-${HOME}/oradba-labs-data}/${lab}"
    if [[ -e "${leftover}" || -n "$(containers "${lab}")" ]]; then
        die "leftovers of ${lab} found (${leftover} or containers) - 'make down LAB=${lab} PURGE=1' first"
    fi
    storage_env "${lab}"
    mkdir -p "${SNAP_OUT}"
    SNAP_LAB="${lab}" SNAP_DIR="${dir}" SNAP_UP_S=0 SNAP_SNAP_S=0 SNAP_DOWN_S=0
    trap snapshot_exit EXIT
    t0=$(date +%s)
    cmd_up "${lab}"
    SNAP_UP_S=$(($(date +%s) - t0))
    t0=$(date +%s)
    LAB="${lab}" LAB_OUT="${SNAP_OUT}" LAB_CONTAINER="$(containers "${lab}" | head -1)" \
        LAB_DATA_DIR="${LAB_DATA_DIR}" REPO_ROOT="${REPO_ROOT}" COMPOSE="${COMPOSE}" "${dir}/hooks/snapshot.sh"
    SNAP_SNAP_S=$(($(date +%s) - t0))
    log_info "snapshot ${lab}: up ${SNAP_UP_S}s, snapshot ${SNAP_SNAP_S}s, output ${SNAP_OUT}"
}

# ------------------------------------------------------------------------------
# Function: copy_reset_lab
# Purpose.: True for a lab that resets by data directory copy (LAB_RESET=copy in lab.env)
# ------------------------------------------------------------------------------
copy_reset_lab() {
    [[ "$(env_value "$1" LAB_RESET)" == "copy" ]]
}

# ------------------------------------------------------------------------------
# Function: copy_services
# Purpose.: Database services of a copy-reset lab that have data (db26, db26b), one per line
# ------------------------------------------------------------------------------
copy_services() {
    local svc
    for svc in db26 db26b; do
        if data_exists "${svc}"; then echo "${svc}"; fi
    done
}

# ------------------------------------------------------------------------------
# Function: stop_clean
# Purpose.: Stop one database container with the grace period of compose.yml
#           (SHUTDOWN IMMEDIATE) and insist on exit code 0 - a cold copy of a
#           database that was killed is not a copy of a consistent database.
#           A container that does not exist counts as stopped.
# Returns.: 0 stopped (or none), 1 ended with another code
# ------------------------------------------------------------------------------
stop_clean() {
    local lab="$1" svc="$2" c st
    c="${lab}-${svc}"
    st=$(${COMPOSE} inspect -f '{{.State.Status}} {{.State.ExitCode}}' "${c}" 2>/dev/null || true)
    [[ -n "${st}" ]] || return 0
    if [[ "${st}" == running* ]]; then
        log_info "${c}: stopping (grace period of compose.yml, SHUTDOWN IMMEDIATE)"
        run compose "${lab}" stop "${svc}"
        st=$(${COMPOSE} inspect -f '{{.State.Status}} {{.State.ExitCode}}' "${c}" 2>/dev/null || true)
    fi
    if [[ "${st}" != "exited 0" ]]; then
        log_error "${c}: state '${st}' after stop, expected 'exited 0' - not a clean shutdown, nothing copied. Look at 'docker logs ${c}' and the alert log"
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# Function: copy_run
# Purpose.: lab_copy.sh <save|restore> for one service in a one-off container of the
#           same image and mounts (as the offline repair of make fra), as root so that
#           cp -a keeps the owner; the copy directory is mounted at /opt/oracle/golden
# ------------------------------------------------------------------------------
copy_run() {
    local lab="$1" svc="$2" what="$3" gdir
    gdir="${LAB_DATA_DIR}/golden/${svc}"
    run mkdir -p "${gdir}"
    run compose "${lab}" run --rm --no-deps -T --user root -v "${gdir}:/opt/oracle/golden" --entrypoint bash "${svc}"         /opt/oracle/common/scripts/lab_copy.sh "${what}"
}

# ------------------------------------------------------------------------------
# Function: keystore_configured
# Purpose.: True if the running database of a container has WALLET_ROOT set
# ------------------------------------------------------------------------------
keystore_configured() {
    local v
    # shellcheck disable=SC2016 # v$parameter is SQL, not a shell variable
    v=$(printf 'SET HEADING OFF FEEDBACK OFF\nSELECT value FROM v$parameter WHERE name = '\''wallet_root'\'';\n' |
        sql_sysdba "$1" 2>/dev/null | tr -d '[:space:]' || true)
    [[ -n "${v}" ]]
}

# ------------------------------------------------------------------------------
# Function: cmd_golden
# Purpose.: Save the finished data directory of a LAB_RESET=copy lab (make golden). The
#           database must be in its start state (no WALLET_ROOT) - what is saved is
#           what make reset brings back. The containers stop and start again.
# ------------------------------------------------------------------------------
cmd_golden() {
    local lab="$1" svc c
    ensure_env "${lab}"
    storage_env "${lab}"
    copy_reset_lab "${lab}" || die "${lab}: LAB_RESET=copy is not set in lab.env - golden is only for labs that reset by copy"
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would check the start state (no WALLET_ROOT), stop ${lab} cleanly, save oradata + dbconfig of $(copy_services | tr '\n' ' ')to ${LAB_DATA_DIR}/golden, start again"
        return 0
    fi
    [[ -n "$(copy_services)" ]] || die "${lab}: no database yet - 'make up LAB=${lab}' first"
    for svc in $(copy_services); do
        c="${lab}-${svc}"
        [[ "$(${COMPOSE} inspect -f '{{.State.Status}}' "${c}" 2>/dev/null || true)" == "running" ]] ||
            die "${c} is not running - 'make up LAB=${lab}' first (the start state is checked in the open database)"
        if keystore_configured "${c}"; then
            die "${c}: WALLET_ROOT is set - the demo has run. Save only the start state: 'make reset LAB=${lab}' first"
        fi
    done
    for svc in $(copy_services); do stop_clean "${lab}" "${svc}" || die "golden aborted"; done
    for svc in $(copy_services); do copy_run "${lab}" "${svc}" save || die "${lab}-${svc}: save failed - see the output above"; done
    log_info "${lab}: copy saved under ${LAB_DATA_DIR}/golden - starting again"
    cmd_up "${lab}"
}

# ------------------------------------------------------------------------------
# Function: cmd_reset_copy
# Purpose.: Reset of a LAB_RESET=copy lab: ask, stop the containers cleanly, put the saved
#           oradata + dbconfig back (wallet included), start again if it was running.
#           Only the services that have a copy; stops before touching anything.
# ------------------------------------------------------------------------------
cmd_reset_copy() {
    local lab="$1" svc list="" was_running="FALSE" reply start
    start=$(date +%s)
    for svc in $(copy_services); do
        [[ -f "${LAB_DATA_DIR}/golden/${svc}/MANIFEST" ]] && list+=" ${svc}"
    done
    [[ -n "${list}" ]] || die "${lab}: no saved copy (${LAB_DATA_DIR}/golden/<db>/MANIFEST) - 'make golden LAB=${lab}' on a fresh lab first"
    for svc in ${list}; do
        [[ "$(${COMPOSE} inspect -f '{{.State.Status}}' "${lab}-${svc}" 2>/dev/null || true)" == "running" ]] && was_running="TRUE"
    done
    log_warn "${lab}: reset puts the saved start state back for:${list} - data, keystore and wallet files of the current state are DELETED"
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would ask, stop${list} cleanly, copy back from ${LAB_DATA_DIR}/golden, start again if it was running"
        return 0
    fi
    if [[ "${ASSUME_YES}" != "TRUE" ]]; then
        [[ -t 0 ]] || die "no terminal for the question - use --yes (make reset LAB=${lab} YES=1)"
        read -r -p "Reset ${lab} from the saved copy? [y/N] " reply
        [[ "${reply}" == [yY] || "${reply}" == [yY][eE][sS] ]] || die "reset of ${lab} cancelled"
    fi
    for svc in ${list}; do stop_clean "${lab}" "${svc}" || die "reset aborted, nothing changed"; done
    for svc in ${list}; do copy_run "${lab}" "${svc}" restore || die "${lab}-${svc}: restore failed - the data directory may be incomplete, do not start; run make reset again"; done
    if [[ "${was_running}" == "TRUE" ]]; then
        cmd_up "${lab}"
    else
        log_info "${lab}: restored - 'make up LAB=${lab}' starts it"
    fi
    log_info "reset (copy) of ${lab} done in $(($(date +%s) - start))s"
}

main() {
    local cmd="" args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help)
                usage
                exit 0
                ;;
            -d | --dry-run)
                DRY_RUN="TRUE"
                shift
                ;;
            --purge | --delete)
                PURGE="1"
                shift
                ;;
            -y | --yes)
                ASSUME_YES="TRUE"
                shift
                ;;
            -*) die "unknown option $1" ;;
            *)
                if [[ -z "${cmd}" ]]; then cmd="$1"; else args+=("$1"); fi
                shift
                ;;
        esac
    done
    case "${cmd}" in
        list) cmd_list ;;
        up | down | reset | rebuild | status | verify | snapshot | fra | golden) "cmd_${cmd}" "${args[@]:-}" ;;
        connect) cmd_connect "${args[@]:-}" ;;
        "")
            usage
            exit 1
            ;;
        *) die "unknown command '${cmd}' - see ${SCRIPT_NAME} --help" ;;
    esac
}

main "$@"
# --- EOF ----------------------------------------------------------------------
