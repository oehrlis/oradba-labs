#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: configure_entra_id.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.11.30
# Revision...: v0.1.0
# Purpose....: Configure (or remove) Microsoft Entra ID token logon in a PDB
#              with configure_entra_id.sql / remove_entra_id.sql.
# Notes......: - Setup hook helper. Values come from lab.env via the container
#                environment: ENTRA_TENANT_ID, ENTRA_DB_APP_ID,
#                ENTRA_DB_APP_ID_URI, ENTRA_USER_EXCLUSIVE.
#              - ENTRA_TENANT_ID unset or empty: skip with a message (the lab
#                works without Entra). Set but another value missing: error.
# Usage......: configure_entra_id.sh [-p PDB] [--remove] [--dry-run] [--help]
# Reference..: oci-labs docs/runbook-entra-oauth.md
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly COMMON_DIR="${COMMON_SCRIPTS_DIR:-/opt/oracle/common/scripts}"

PDB="LABPDB1"
REMOVE=false
DRY_RUN=false

# ------------------------------------------------------------------------------
# Function...: usage
# Purpose....: Print usage and exit
# ------------------------------------------------------------------------------
usage() {
    cat << EOF
Usage: ${SCRIPT_NAME} [-p PDB] [--remove] [--dry-run] [--help]

Configure Microsoft Entra ID token logon in PDB (default: LABPDB1).

Options:
  -p, --pdb PDB  Target PDB
  --remove       Revert: NOAUDIT/drop policy, drop users and role, reset parameters
  --dry-run      Print the SQL*Plus input, change nothing
  -h, --help     Show this help

Environment (from lab.env):
  ENTRA_TENANT_ID       Entra tenant ID (empty = skip)
  ENTRA_DB_APP_ID       application (client) ID of the database app registration
  ENTRA_DB_APP_ID_URI   Application ID URI of the database app (token audience)
  ENTRA_USER_EXCLUSIVE  UPN of the Entra user mapped to schema LUKE
EOF
    exit "${1:-0}"
}

# ------------------------------------------------------------------------------
# Function...: parse_args
# Purpose....: Parse command line options
# ------------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -p | --pdb) PDB="${2:?ERROR: --pdb needs a value}"; shift ;;
            --remove) REMOVE=true ;;
            --dry-run) DRY_RUN=true ;;
            -h | --help) usage 0 ;;
            *) echo "ERROR: unknown option: $1" >&2; usage 1 ;;
        esac
        shift
    done
}

# ------------------------------------------------------------------------------
# Function...: main
# Purpose....: Skip, configure or remove Entra ID logon
# ------------------------------------------------------------------------------
main() {
    parse_args "$@"

    local run=(bash "${COMMON_DIR}/run_sql_script.sh" -p "${PDB}")
    if [[ "${DRY_RUN}" == true ]]; then
        run+=(--dry-run)
    fi

    if [[ "${REMOVE}" == true ]]; then
        "${run[@]}" remove_entra_id.sql
        return 0
    fi

    if [[ -z "${ENTRA_TENANT_ID:-}" ]]; then
        echo "INFO: ${SCRIPT_NAME} - ENTRA_TENANT_ID not set, Entra ID logon not configured (see lab.env.example)"
        return 0
    fi

    local var missing=()
    for var in ENTRA_DB_APP_ID ENTRA_DB_APP_ID_URI ENTRA_USER_EXCLUSIVE; do
        if [[ -z "${!var:-}" ]]; then
            missing+=("${var}")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "ERROR: ENTRA_TENANT_ID is set but ${missing[*]} missing in lab.env" >&2
        exit 1
    fi

    "${run[@]}" -e ENTRA_TENANT_ID -e ENTRA_DB_APP_ID -e ENTRA_DB_APP_ID_URI -e ENTRA_USER_EXCLUSIVE \
        configure_entra_id.sql
}

main "$@"
# - EOF ------------------------------------------------------------------------
