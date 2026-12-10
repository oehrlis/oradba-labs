#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: tls_probe.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.09
# Revision...: v0.1.0
# Purpose....: PQC evidence run - one TLS test variant: write the server and
#              client sqlnet.ora parameters, restart the listener, capture the
#              handshake with tcpdump, connect with SQL*Plus and print
#              NETWORK_PROTOCOL / TLS_VERSION / TLS_CIPHERSUITE and the
#              NETWORK_SERVICE_BANNER of the session.
# Notes......: - Runs inside a throwaway container as oracle; tcpdump needs
#                cap_net_raw (set once as root with setcap).
#              - Parameters go into a marked block (BEGIN/END PQC_PROBE) of the
#                server sqlnet.ora and of the client sqlnet.ora; every call
#                replaces the block, so the variants do not add up.
#              - Password from PQC_PWD_FILE, sent to SQL*Plus on stdin only.
# Usage......: tls_probe.sh -l LABEL -a ALIAS -c CLIENT_DIR [-p PORT]
#                [-s "server params"] [-k "client params"] [-L "listener.ora params"] [-R]
#                [--dry-run] [--help]
#              Parameters are separated by ';', e.g. -s "TLS_VERSION=1.3;TLS_KEY_EXCHANGE_GROUPS=hybrid"
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly PQC_PWD_FILE="${PQC_PWD_FILE:-/tmp/.pwd}"
readonly OUT_DIR="${OUT_DIR:-/tmp/pqc}"
readonly CONNECT_USER="${CONNECT_USER:-system}"

LABEL=""
ALIAS=""
CLIENT_DIR=""
PORT="2484"
SRV_PARAMS=""
CLI_PARAMS=""
LSNR_PARAMS=""
DRY_RUN=false
RESTART=true

# ------------------------------------------------------------------------------
# Function...: usage
# Purpose....: Print usage and exit
# ------------------------------------------------------------------------------
usage() {
    sed -n '/^# Usage/,/^# License/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'
    exit "${1:-0}"
}

# ------------------------------------------------------------------------------
# Function...: parse_args
# Purpose....: Parse command line options
# ------------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -l) LABEL="${2:?ERROR: -l needs a value}"; shift ;;
            -a) ALIAS="${2:?ERROR: -a needs a value}"; shift ;;
            -c) CLIENT_DIR="${2:?ERROR: -c needs a value}"; shift ;;
            -p) PORT="${2:?ERROR: -p needs a value}"; shift ;;
            -s) SRV_PARAMS="${2-}"; shift ;;
            -k) CLI_PARAMS="${2-}"; shift ;;
            -L) LSNR_PARAMS="${2-}"; shift ;;
            -R | --no-restart) RESTART=false ;;
            --dry-run) DRY_RUN=true ;;
            -h | --help) usage 0 ;;
            *) echo "ERROR: unknown option: $1" >&2; usage 1 ;;
        esac
        shift
    done
    if [[ -z "${LABEL}" || -z "${ALIAS}" || -z "${CLIENT_DIR}" ]]; then
        echo "ERROR: ${SCRIPT_NAME}: -l, -a and -c are required" >&2
        usage 1
    fi
}

# ------------------------------------------------------------------------------
# Function...: set_block
# Purpose....: Replace the PQC_PROBE block of a sqlnet.ora with new parameters
# ------------------------------------------------------------------------------
set_block() {
    local file="$1" params="$2" tmp
    tmp="$(mktemp)"
    awk '/^# BEGIN PQC_PROBE/{skip=1} !skip{print} /^# END PQC_PROBE/{skip=0}' "${file}" > "${tmp}"
    {
        echo "# BEGIN PQC_PROBE"
        if [[ -n "${params}" ]]; then
            tr ';' '\n' <<< "${params}"
        fi
        echo "# END PQC_PROBE"
    } >> "${tmp}"
    cat "${tmp}" > "${file}"
    rm -f "${tmp}"
}

# ------------------------------------------------------------------------------
# Function...: restart_listener
# Purpose....: Restart the listener so it reads the new server sqlnet.ora and
#              let the instance register again
# ------------------------------------------------------------------------------
restart_listener() {
    local service="${ALIAS%_TCP}" status i
    lsnrctl stop > /dev/null 2>&1 || true
    lsnrctl start > /dev/null
    # a server sqlnet.ora with only EZTLS breaks the local BEQ logon
    # (TNS-12650), so registration may have to wait for LREG
    sqlplus -s / as sysdba <<< "alter system register;" > /dev/null 2>&1 || true
    for i in $(seq 1 30); do
        status="$(lsnrctl status 2>&1 || true)"
        if grep -qi "service \"${service}\"" <<< "${status}"; then
            return 0
        fi
        sleep 3
    done
    echo "WARN: service ${service} not registered after ${i} checks" >&2
}

# ------------------------------------------------------------------------------
# Function...: run_session
# Purpose....: Connect and print the TLS attributes of the session
# ------------------------------------------------------------------------------
run_session() {
    local pwd
    pwd="$(cat "${PQC_PWD_FILE}")"
    # connect string and SQL on stdin: the password is not on a command line
    # shellcheck disable=SC2016  # $ in v$session_connect_info is SQL, not shell
    printf '%s\n' \
        "connect ${CONNECT_USER}/\"${pwd}\"@${ALIAS}" \
        'set heading off feedback off pagesize 0 linesize 200' \
        "select 'NETWORK_PROTOCOL=' || sys_context('USERENV','NETWORK_PROTOCOL') from dual;" \
        "select 'TLS_VERSION=' || sys_context('USERENV','TLS_VERSION') from dual;" \
        "select 'TLS_CIPHERSUITE=' || sys_context('USERENV','TLS_CIPHERSUITE') from dual;" \
        'select '"'"'BANNER='"'"' || network_service_banner from v$session_connect_info where sid = sys_context('"'"'USERENV'"'"','"'"'SID'"'"');' \
        'exit' |
        TNS_ADMIN="${CLIENT_DIR}" sqlplus -s -L /nolog 2>&1 || true
}

# ------------------------------------------------------------------------------
# Function...: main
# Purpose....: Configure, capture, connect, report
# ------------------------------------------------------------------------------
main() {
    parse_args "$@"
    local srv_sqlnet pcap tpid
    srv_sqlnet="$(readlink -f "${ORACLE_HOME}/network/admin/sqlnet.ora")"
    pcap="${OUT_DIR}/${LABEL}.pcap"

    echo "== ${LABEL} ($(date -u +%FT%TZ), $(sqlplus -v | grep -o 'Version [0-9.]*'))"
    echo "server sqlnet.ora: ${SRV_PARAMS:-<no TLS parameters>}"
    echo "client sqlnet.ora: ${CLI_PARAMS:-<no TLS parameters>}"
    echo "listener.ora: ${LSNR_PARAMS:-<no TLS parameters>}"
    echo "alias: ${ALIAS}, port ${PORT}"
    if [[ "${DRY_RUN}" == true ]]; then
        echo "INFO: dry run - would change ${srv_sqlnet} and ${CLIENT_DIR}/sqlnet.ora"
        return 0
    fi

    mkdir -p "${OUT_DIR}"
    set_block "${srv_sqlnet}" "${SRV_PARAMS}"
    set_block "${CLIENT_DIR}/sqlnet.ora" "${CLI_PARAMS}"
    set_block "$(readlink -f "${ORACLE_HOME}/network/admin/listener.ora")" "${LSNR_PARAMS}"
    if [[ "${RESTART}" == true ]]; then
        restart_listener
    else
        echo "listener: not restarted"
    fi

    tcpdump -i any -s 0 -U -w "${pcap}" "tcp port ${PORT}" > /dev/null 2>&1 &
    tpid=$!
    sleep 2
    run_session
    sleep 2
    kill "${tpid}" 2> /dev/null || true
    wait "${tpid}" 2> /dev/null || true
    echo "pcap: ${pcap}"
}

main "$@"
