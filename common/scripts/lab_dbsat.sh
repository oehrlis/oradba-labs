#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_dbsat.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.16
# Revision...: v0.1.0
# Purpose....: Run the Oracle Database Security Assessment Tool (DBSAT) against
#              one PDB of a running oradba-labs lab (host side of run_dbsat.sh).
# Notes......: - make dbsat LAB=<lab> DB=<db19|db26> PDB=<pdb> calls this script.
#              - DBSAT is not part of this repository (Oracle license): the zip
#                lives in <LAB_DATA_BASE>/<lab>/shared/dbsat/ (LAB_DATA_BASE
#                default ~/oradba-labs-data; the folder is /opt/oracle/data/dbsat
#                in the containers), outside the repo. DBSAT_ZIP=<file> picks a
#                zip in that folder.
#              - Report/discover need Java 17+/21+: a JRE 21 is copied from a
#                local image into <lab>/shared/tools/jre21 (provide_jre.sh),
#                shared by db19 and db26 of the lab. Without it the
#                collection still runs.
#              - Output: <LAB_DATA_BASE>/<lab>/shared/dbsat/out/<db>/dbsat_<pdb>.*
#              - The DBSAT account gets a random password per run (environment
#                variable of this process, never on a command line) and is
#                dropped after the run (--keep-user keeps it).
#              - No perl in the container (seclab db26): run_dbsat.sh warns
#                that the OS rules are missing - it never stays silent.
#              - Mechanics: run_dbsat.sh and its helpers come from
#                oracle-free-labs v1.8.0 (decision Stefan 2026-12-16).
# Usage......: lab_dbsat.sh --lab LAB --db db19|db26 --pdb PDB [options]
# Reference..: https://github.com/oehrlis/oradba-labs, docs/dbsat.md
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

# container CLI: docker (default) or podman, same switch as labctl.sh (COMPOSE=podman)
COMPOSE="${COMPOSE:-docker}"
readonly SCRIPT_NAME="${0##*/}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
REPO_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly REPO_DIR
# shellcheck source=common/scripts/lib_java.sh
source "${SCRIPT_DIR}/lib_java.sh"
# shellcheck source=common/scripts/lib_assess.sh
source "${SCRIPT_DIR}/lib_assess.sh"

# LAB_CONTAINER_COMMON: test only - a copy of common/scripts in the container (docker cp), for a branch
# that is not the checkout mounted at /opt/oracle/common/scripts
readonly CONTAINER_COMMON="${LAB_CONTAINER_COMMON:-/opt/oracle/common/scripts}"
readonly CONTAINER_DATA="/opt/oracle/data"
readonly DBSAT_USER="DBSAT_USER"

LAB=""
DB=""
PDB=""
SERVICE=""
MODES="collect,report"
KEEP_USER=false
DO_DELETE=false
ASSUME_YES=false
DRY_RUN=false
EXTRA_ARGS=()

# ------------------------------------------------------------------------------
# Function...: usage
# Purpose....: Print usage (to stderr on a non-zero exit code) and exit
# ------------------------------------------------------------------------------
usage() {
    local rc="${1:-0}"
    if [[ ${rc} -ne 0 ]]; then
        exec >&2
    fi
    cat << EOF
Usage: ${SCRIPT_NAME} --lab LAB --db db19|db26 --pdb PDB [options] [-- run_dbsat.sh options]

Run DBSAT against one PDB of a running lab (container <lab>-<db>).

Options:
  -l, --lab NAME        Lab (labs/<name>), e.g. seclab
  -d, --db NAME         db19 or db26
  -p, --pdb NAME        PDB to assess, e.g. DEMOPDB
  -s, --service NAME    Listener service of the PDB (default: <pdb>.<db_domain>)
  -m, --mode LIST       collect, report, discover, all (default: ${MODES})
      --keep-user       Keep the ${DBSAT_USER} account after the run
      --delete          Drop the ${DBSAT_USER} account and remove the output of this
                        lab/db (asks first, --yes skips the question)
  -y, --yes             No question
  -n, --dry-run         Check prerequisites and show the steps, change nothing
  -h, --help            Show this help

Environment: DBSAT_ZIP=<file in <LAB_DATA_BASE>/<lab>/shared/dbsat/>, ASSESS_JRE_IMAGE=<image>
Everything after -- goes to run_dbsat.sh (e.g. -- -m discover -g -S SCOTT).

Exit codes: 0 done, 1 error, 4 no DBSAT zip, 5 no Java for report/discover
EOF
    exit "${rc}"
}

# ------------------------------------------------------------------------------
# Function...: log_info / log_warn / die
# Purpose....: Output helpers (errors and warnings to stderr)
# ------------------------------------------------------------------------------
log_info() { echo "INFO: $*"; }
log_warn() { echo "WARN: $*" >&2; }
die() {
    echo "ERROR: $*" >&2
    exit 1
}

# ------------------------------------------------------------------------------
# Function...: parse_args
# Purpose....: Parse and validate the command line
# ------------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -l | --lab) LAB="${2:?missing value for $1}"; shift 2 ;;
            -d | --db) DB="${2:?missing value for $1}"; shift 2 ;;
            -p | --pdb) PDB="${2:?missing value for $1}"; shift 2 ;;
            -s | --service) SERVICE="${2:?missing value for $1}"; shift 2 ;;
            -m | --mode) MODES="${2:?missing value for $1}"; shift 2 ;;
            --keep-user) KEEP_USER=true; shift ;;
            --delete) DO_DELETE=true; shift ;;
            -y | --yes) ASSUME_YES=true; shift ;;
            -n | --dry-run) DRY_RUN=true; shift ;;
            -h | --help) usage 0 ;;
            --) shift; EXTRA_ARGS=("$@"); break ;;
            *) echo "ERROR: unknown option $1" >&2; usage 1 ;;
        esac
    done
    if [[ -z "${LAB}" || -z "${DB}" || -z "${PDB}" ]]; then
        echo "ERROR: --lab, --db and --pdb are required" >&2
        usage 1
    fi
    [[ "${LAB}" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "--lab ${LAB}: lower case letters, digits, _ and - only"
    case "${DB}" in
        db19 | db26) ;;
        *) die "--db ${DB}: db19 or db26" ;;
    esac
    [[ "${PDB}" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]] || die "--pdb ${PDB}: not a PDB name"
    [[ -d "${REPO_DIR}/labs/${LAB}" ]] || die "no lab ${LAB} (labs/${LAB})"
    PDB="$(printf '%s' "${PDB}" | tr '[:lower:]' '[:upper:]')"
}

# ------------------------------------------------------------------------------
# Function...: data_base
# Purpose....: Print LAB_DATA_BASE of the lab (lab.env, default ~/oradba-labs-data)
# ------------------------------------------------------------------------------
data_base() {
    local base="" env_file="${REPO_DIR}/labs/${LAB}/lab.env" line
    if [[ -r "${env_file}" ]]; then
        while IFS= read -r line; do
            case "${line}" in
                LAB_DATA_BASE=*) base="${line#LAB_DATA_BASE=}" ;;
            esac
        done < "${env_file}"
    fi
    base="${base:-${HOME}/oradba-labs-data}"
    base="${base/#\~/${HOME}}"
    echo "${base}"
}

# ------------------------------------------------------------------------------
# Function...: container_exec
# Purpose....: docker exec in the lab container (extra docker options first)
# ------------------------------------------------------------------------------
container_exec() {
    ${COMPOSE} exec "$@"
}

# ------------------------------------------------------------------------------
# Function...: resolve_service
# Purpose....: Print the listener service of PDB: <pdb>.<db_domain> in lower case
#              (the listener registers the domain, a bare name gets ORA-12514)
# ------------------------------------------------------------------------------
resolve_service() {
    local out
    out="$(printf '%s\n' \
        'set heading off feedback off pagesize 0 verify off' \
        "alter session set container = ${PDB};" \
        "select lower(sys_context('USERENV','CON_NAME')) || nvl2(value, '.' || value, '') from v\$parameter where name = 'db_domain';" \
        | ${COMPOSE} exec -i "${CONTAINER}" sqlplus -s / as sysdba 2>&1)" || true
    out="${out//$'\r'/}"
    # the last non-empty line is the service
    local line svc=""
    while IFS= read -r line; do
        if [[ -n "${line// /}" ]]; then
            svc="${line}"
        fi
    done <<< "${out}"
    if [[ ! "${svc}" =~ ^[a-z][a-z0-9_.]*$ ]]; then
        die "cannot determine the service of ${PDB} in ${CONTAINER} - is the PDB open? (got: ${svc:-nothing}); use --service"
    fi
    echo "${svc}"
}

# ------------------------------------------------------------------------------
# Function...: do_delete
# Purpose....: Drop the DBSAT account and remove the output of this lab/db
# ------------------------------------------------------------------------------
do_delete() {
    local out_host="$1" answer=""
    log_info "delete: account ${DBSAT_USER} in ${PDB} of ${CONTAINER} and ${out_host}"
    if [[ "${DRY_RUN}" == true ]]; then
        log_info "dry run - nothing deleted"
        return 0
    fi
    if [[ "${ASSUME_YES}" != true ]]; then
        read -r -p "Delete? [y/N] " answer || true
        case "${answer}" in
            y | Y | yes) ;;
            *) log_info "cancelled"; return 0 ;;
        esac
    fi
    container_exec -e "COMMON_SCRIPTS_DIR=${CONTAINER_COMMON}" -e "SQL_LOG_DIR=${CONTAINER_DATA}/dbsat/logs" \
        "${CONTAINER}" "${CONTAINER_COMMON}/run_sql_script.sh" -p "${PDB}" drop_dbsat_user.sql "${DBSAT_USER}"
    if [[ -d "${out_host}" ]]; then
        rm -rf "${out_host}"
        log_info "removed ${out_host}"
    fi
}

# ------------------------------------------------------------------------------
# Function...: main
# Purpose....: Check, provide Java, run run_dbsat.sh in the container
# ------------------------------------------------------------------------------
main() {
    parse_args "$@"
    CONTAINER="${LAB}-${DB}"
    local base shared zip_dir zip version min_java out_rel out_host out_container rc=0
    base="$(data_base)"
    # /opt/oracle/data in the containers = <LAB_DATA_BASE>/<lab>/shared (compose.yml)
    shared="${base}/${LAB}/shared"
    zip_dir="${shared}/dbsat"
    out_rel="dbsat/out/${DB}"
    out_host="${shared}/${out_rel}"
    out_container="${CONTAINER_DATA}/${out_rel}"

    if [[ "$(${COMPOSE} inspect -f '{{.State.Running}}' "${CONTAINER}" 2> /dev/null || true)" != true ]]; then
        die "container ${CONTAINER} is not running - make up LAB=${LAB}"
    fi
    # SQL logs of the DBSAT account scripts (spooling into a missing folder fails the script with SP2-0606)
    if [[ "${DRY_RUN}" != true ]]; then
        mkdir -p "${shared}/dbsat/logs"
    fi
    if [[ "${DO_DELETE}" == true ]]; then
        do_delete "${out_host}"
        return 0
    fi

    if [[ -n "${DBSAT_ZIP:-}" ]]; then
        zip="${DBSAT_ZIP}"
        [[ "${zip}" == /* ]] || zip="${zip_dir}/${zip}"
        [[ -f "${zip}" && -r "${zip}" ]] || die "DBSAT_ZIP=${DBSAT_ZIP}: not a readable file"
        case "${zip}" in
            "${zip_dir}"/*) ;;
            *) die "DBSAT_ZIP=${zip}: must be inside ${zip_dir} (the container sees that folder only)" ;;
        esac
    else
        zip="$(newest_zip "${zip_dir}" "dbsat*.zip")"
    fi
    if [[ -z "${zip}" ]]; then
        {
            echo "ERROR: no readable dbsat*.zip in ${zip_dir}"
            echo "       DBSAT is not part of this repository (Oracle license terms)."
            echo "       1. Download DBSAT (Oracle account required): https://www.oracle.com/database/technologies/security/dbsat.html"
            echo "       2. Copy the zip to ${zip_dir}/ (mkdir -p first)"
            echo "       3. Run again: make dbsat LAB=${LAB} DB=${DB} PDB=${PDB}"
            dangling_links "${zip_dir}" "dbsat*.zip" | sed -e 's/^/       dangling symlink (not visible in the container): /'
        } >&2
        return 4
    fi
    version="$(dbsat_zip_version "${zip}")"
    [[ -n "${version}" ]] || die "no DBSAT release found in ${zip} - not a DBSAT archive?"
    min_java="$(dbsat_min_java "${version}")" || die "DBSAT ${version} (${zip}) is not supported - supported: 4.x, 26.x"
    log_info "DBSAT ${version} (${zip##*/}), Java ${min_java}+ for report/discover, container ${CONTAINER}, PDB ${PDB}"

    if [[ -z "${SERVICE}" ]]; then
        SERVICE="$(resolve_service)"
    fi
    log_info "service ${SERVICE}, output ${out_host}"

    if [[ "${DRY_RUN}" == true ]]; then
        log_info "dry run - would provide a JRE ${min_java}, run run_dbsat.sh -m ${MODES} and drop ${DBSAT_USER} afterwards"
        return 0
    fi

    mkdir -p "${out_host}"
    case "${MODES}" in
        *report* | *discover* | *all*)
            local jre_rc=0
            "${SCRIPT_DIR}/provide_jre.sh" --min-java "${min_java}" "${CONTAINER}" || jre_rc=$?
            if [[ ${jre_rc} -eq 1 ]]; then
                die "provide_jre.sh exit 1 - container problem, DBSAT not started"
            elif [[ ${jre_rc} -ne 0 ]]; then
                log_warn "no JRE ${min_java} in ${CONTAINER} (provide_jre.sh exit ${jre_rc}) - report/discover will stop with exit 5"
            fi
            ;;
    esac

    # random password per run: passed by variable name, never on a command line
    local pw
    pw="Ds1_$(openssl rand -hex 12)"
    export DBSAT_PWD="${pw}"
    log_info "run_dbsat.sh -s ${SERVICE} -p ${PDB} -m ${MODES}"
    container_exec -e DBSAT_PWD -e "COMMON_SCRIPTS_DIR=${CONTAINER_COMMON}" \
        -e "SQL_LOG_DIR=${CONTAINER_DATA}/dbsat/logs" "${CONTAINER}" \
        "${CONTAINER_COMMON}/run_dbsat.sh" -s "${SERVICE}" -p "${PDB}" -m "${MODES}" -e DBSAT_PWD \
        -z "${CONTAINER_DATA}/dbsat" -Z "${CONTAINER_DATA}/${zip#"${shared}"/}" -o "${out_container}" \
        "${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}" || rc=$?
    unset DBSAT_PWD

    if [[ "${KEEP_USER}" != true ]]; then
        log_info "dropping ${DBSAT_USER} in ${PDB}"
        container_exec -e "COMMON_SCRIPTS_DIR=${CONTAINER_COMMON}" -e "SQL_LOG_DIR=${CONTAINER_DATA}/dbsat/logs" \
            "${CONTAINER}" "${CONTAINER_COMMON}/run_sql_script.sh" -p "${PDB}" \
            -l drop_dbsat_user drop_dbsat_user.sql "${DBSAT_USER}" > /dev/null \
            || log_warn "could not drop ${DBSAT_USER} in ${PDB} - make dbsat ... --delete"
    fi
    if [[ ${rc} -ne 0 ]]; then
        log_warn "run_dbsat.sh exit ${rc}"
        return "${rc}"
    fi
    log_info "reports: ${out_host}"
}

main "$@"
# - EOF ------------------------------------------------------------------------
