#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: 02_tcps.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.09
# Revision...: v0.1.0
# Purpose....: PQC evidence run - TCPS for the throwaway 19.33 CDB: server
#              wallet with a self-signed RSA 2048 / SHA-256 certificate
#              (auto-login only), client wallet with the trusted certificate,
#              listener on TCP 1521 and TCPS 2484, client TNS_ADMIN directories
#              /tmp/client19 (wallet) and /tmp/client19nw (no wallet).
# Notes......: The 19.33 image has no configTcps.sh, so this is done by hand.
#              Runs inside the container as oracle, once.
# Usage......: docker exec pqc19 bash /tmp/02_tcps.sh [--help]
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

readonly HOST="${TCPS_HOSTNAME:-pqc19}"
readonly PDB="${ORACLE_PDB:-PQCPDB1}"
readonly SRV_WALLET="${ORACLE_BASE}/admin/${ORACLE_SID}/tls_wallet"
readonly CLI_DIR=/tmp/client19
readonly CLI_NW_DIR=/tmp/client19nw
readonly NET="${ORACLE_HOME}/network/admin"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    echo "Usage: ${0##*/} - configure TCPS for ${ORACLE_SID} (throwaway container)"
    exit 0
fi

main() {
    mkdir -p "${SRV_WALLET}" "${CLI_DIR}" "${CLI_NW_DIR}"
    orapki wallet create -wallet "${SRV_WALLET}" -auto_login_only
    orapki wallet add -wallet "${SRV_WALLET}" -dn "CN=${HOST}" -keysize 2048 \
        -self_signed -validity 365 -sign_alg sha256 -auto_login_only
    orapki wallet export -wallet "${SRV_WALLET}" -dn "CN=${HOST}" -cert /tmp/server.crt
    orapki wallet create -wallet "${CLI_DIR}" -auto_login_only
    orapki wallet add -wallet "${CLI_DIR}" -trusted_cert -cert /tmp/server.crt -auto_login_only

    cat > "${NET}/listener.ora" << EOF
LISTENER =
  (DESCRIPTION_LIST =
    (DESCRIPTION =
      (ADDRESS = (PROTOCOL = TCP)(HOST = 0.0.0.0)(PORT = 1521))
      (ADDRESS = (PROTOCOL = TCPS)(HOST = 0.0.0.0)(PORT = 2484))))
WALLET_LOCATION = (SOURCE = (METHOD = FILE)(METHOD_DATA = (DIRECTORY = ${SRV_WALLET})))
SSL_CLIENT_AUTHENTICATION = FALSE
EOF
    cat > "${NET}/sqlnet.ora" << EOF
NAMES.DIRECTORY_PATH = (TNSNAMES, EZCONNECT)
WALLET_LOCATION = (SOURCE = (METHOD = FILE)(METHOD_DATA = (DIRECTORY = ${SRV_WALLET})))
SSL_CLIENT_AUTHENTICATION = FALSE
EOF
    local tns
    tns="PQCPDB1=(DESCRIPTION=(ADDRESS=(PROTOCOL=TCPS)(HOST=${HOST})(PORT=2484))(CONNECT_DATA=(SERVER=dedicated)(SERVICE_NAME=${PDB})))
PQCPDB1_TCP=(DESCRIPTION=(ADDRESS=(PROTOCOL=TCP)(HOST=${HOST})(PORT=1521))(CONNECT_DATA=(SERVER=dedicated)(SERVICE_NAME=${PDB})))"
    echo "${tns}" > "${CLI_DIR}/tnsnames.ora"
    echo "${tns}" > "${CLI_NW_DIR}/tnsnames.ora"
    cat > "${CLI_DIR}/sqlnet.ora" << EOF
NAMES.DIRECTORY_PATH = (TNSNAMES)
WALLET_LOCATION = (SOURCE = (METHOD = FILE)(METHOD_DATA = (DIRECTORY = ${CLI_DIR})))
SSL_CLIENT_AUTHENTICATION = FALSE
EOF
    echo "NAMES.DIRECTORY_PATH = (TNSNAMES)" > "${CLI_NW_DIR}/sqlnet.ora"
    lsnrctl start > /dev/null
    sqlplus -s / as sysdba <<< "alter system register;"
    orapki wallet display -wallet "${SRV_WALLET}" -complete | grep -E 'Subject|Signature|Key Length'
}

main "$@"
