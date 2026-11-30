#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: enable_tcps.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.11.30
# Revision...: v0.1.0
# Purpose....: Enable a TCPS listener endpoint once, using the image's own
#              configTcps.sh (self-signed certificate, server and client wallet,
#              listener and sqlnet entries under oradata/dbconfig/<SID>).
# Notes......: - Startup hook helper: runs on every start, but configTcps.sh
#                rebuilds the wallet and a NEW certificate on every call, so it
#                is called only while the server wallet has no certificate.
#                Clients keep trusting the same certificate across restarts.
#              - LAB_TCPS=true|false (case-insensitive). Unset or false: skip
#                with a message. Any other value: error.
#              - TCPS_PORT (default 2484) is the port inside the container;
#                the certificate CN is TCPS_HOSTNAME (default localhost), the
#                name clients use through the 127.0.0.1 port mapping.
#              - Re-create on purpose: --force (new certificate, clients must
#                re-import the client wallet).
# Usage......: enable_tcps.sh [-p PDB] [--force] [--dry-run] [--help]
# Reference..: /opt/oracle/scripts/base/configTcps.sh (Oracle container image)
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly CONFIG_TCPS="${CONFIG_TCPS:-/opt/oracle/scripts/base/configTcps.sh}"

PDB="${ORACLE_PDB:-}"
FORCE=false
DRY_RUN=false

# ------------------------------------------------------------------------------
# Function...: usage
# Purpose....: Print usage and exit
# ------------------------------------------------------------------------------
usage() {
    cat << EOF
Usage: ${SCRIPT_NAME} [-p PDB] [--force] [--dry-run] [--help]

Enable TCPS once via the image's configTcps.sh (LAB_TCPS=true).

Options:
  -p, --pdb PDB  PDB for the TCPS alias in the client tnsnames.ora (default: ORACLE_PDB)
  --force     Rebuild wallet and certificate even if they exist
  --dry-run   Print what would happen, change nothing
  -h, --help  Show this help

Environment:
  LAB_TCPS       true|false - enable TCPS (default: false)
  TCPS_PORT      listener port inside the container (default: 2484)
  TCPS_HOSTNAME  certificate CN = host name clients connect to (default: localhost)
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
            --force) FORCE=true ;;
            --dry-run) DRY_RUN=true ;;
            -h | --help) usage 0 ;;
            *) echo "ERROR: unknown option: $1" >&2; usage 1 ;;
        esac
        shift
    done
}

# ------------------------------------------------------------------------------
# Function...: tcps_requested
# Purpose....: Evaluate LAB_TCPS; unknown values are an error, not a default
# ------------------------------------------------------------------------------
tcps_requested() {
    case "${LAB_TCPS:-false}" in
        [Tt][Rr][Uu][Ee]) return 0 ;;
        [Ff][Aa][Ll][Ss][Ee] | "") return 1 ;;
        *) echo "ERROR: LAB_TCPS must be true or false, got '${LAB_TCPS}'" >&2; exit 2 ;;
    esac
}

# ------------------------------------------------------------------------------
# Function...: main
# Purpose....: Skip, report or configure TCPS
# ------------------------------------------------------------------------------
main() {
    parse_args "$@"

    if ! tcps_requested; then
        echo "INFO: ${SCRIPT_NAME} - LAB_TCPS is not true, TCPS stays off (set LAB_TCPS=true in lab.env)"
        return 0
    fi

    local sid wallet port host
    sid="${ORACLE_SID:-$(grep "${ORACLE_HOME}" /etc/oratab | cut -d: -f1)}"
    wallet="${ORACLE_BASE:-/opt/oracle}/oradata/dbconfig/${sid}/.tls-wallet"
    port="${TCPS_PORT:-2484}"
    host="${TCPS_HOSTNAME:-localhost}"

    if [[ ! -x "${CONFIG_TCPS}" && ! -r "${CONFIG_TCPS}" ]]; then
        echo "ERROR: ${CONFIG_TCPS} not found - this image does not ship the TCPS script" >&2
        exit 1
    fi

    if [[ -s "${wallet}/cwallet.sso" && "${FORCE}" == false ]]; then
        echo "INFO: ${SCRIPT_NAME} - TCPS wallet exists (${wallet}), certificate kept; --force rebuilds it"
        return 0
    fi

    if [[ "${DRY_RUN}" == true ]]; then
        echo "INFO: dry run - would call ${CONFIG_TCPS} ${port} ${host} (SID ${sid}, wallet ${wallet})"
        return 0
    fi

    echo "INFO: ${SCRIPT_NAME} - configuring TCPS on port ${port}, certificate CN=${host}, SID ${sid}"
    ORACLE_PDB="${PDB}" bash "${CONFIG_TCPS}" "${port}" "${host}"
    echo "INFO: ${SCRIPT_NAME} - TCPS enabled; client wallet: ${ORACLE_BASE:-/opt/oracle}/oradata/clientWallet/${sid}"
}

main "$@"
# - EOF ------------------------------------------------------------------------
