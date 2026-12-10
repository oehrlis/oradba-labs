#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: 01_create_db.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.09
# Revision...: v0.1.0
# Purpose....: PQC evidence run - create a throwaway CDB (CDB19 + PQCPDB1) with
#              dbca in a 'docker run --rm' container of oradba/database:19.33-ee.
#              The image ships the Oracle home only, no database runtime.
# Notes......: - Runs inside the container as oracle. Not a lab, no init layer:
#                the container and the database are thrown away afterwards.
#              - Password from /tmp/.pwd (docker cp from the host, mode 600),
#                never on the command line of the host or in a log.
# Usage......: docker exec pqc19 bash /tmp/01_create_db.sh [--help]
#              The container must run with --init (docker run --rm --init ...):
#              with sleep as PID 1 a dead PMON stays defunct and dbca fails
#              with ORA-01081.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

readonly SID="${ORACLE_SID:-CDB19}"
readonly PDB="${ORACLE_PDB:-PQCPDB1}"
readonly PQC_PWD_FILE="${PQC_PWD_FILE:-/tmp/.pwd}"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    echo "Usage: ${0##*/} - create ${SID}/${PDB} with dbca (throwaway container)"
    exit 0
fi

main() {
    local pwd
    [[ -s "${PQC_PWD_FILE}" ]] || { echo "ERROR: ${PQC_PWD_FILE} missing or empty" >&2; exit 1; }
    pwd="$(cat "${PQC_PWD_FILE}")"
    mkdir -p /opt/oracle/oradata /opt/oracle/fra
    # Passwords as dbca arguments: visible in 'ps' inside the throwaway
    # container only, never in a log or on the host command line.
    dbca -silent -createDatabase \
        -templateName General_Purpose.dbc \
        -gdbName "${SID}" -sid "${SID}" \
        -createAsContainerDatabase true -numberOfPDBs 1 -pdbName "${PDB}" \
        -characterSet AL32UTF8 -totalMemory 2048 \
        -datafileDestination /opt/oracle/oradata \
        -recoveryAreaDestination /opt/oracle/fra -recoveryAreaSize 8192 \
        -emConfiguration NONE -useOMF true \
        -sysPassword "${pwd}" -systemPassword "${pwd}" -pdbAdminPassword "${pwd}"
}

main "$@"
