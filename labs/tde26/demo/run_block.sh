#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: run_block.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-28
# Revision...: 0.1.0
# Purpose....: Run a demo block of tde26 as SYSDBA inside the database container.
# Notes......: - Runs IN the container (docker exec), working directory /opt/oracle/demo.
#              - ask (default): sqlplus interactive, the block asks for the keystore
#                password with ACCEPT ... HIDE. Needs a terminal (docker exec -it).
#              - env (tests): the password comes from TDE_KEYSTORE_PWD of the container
#                environment (lab.env) and reaches sqlplus on stdin only - not on a
#                command line, not in a file, not in a log. The block's own output does
#                not contain it (ECHO OFF, VERIFY OFF).
#              - Extra arguments go to the block after the password mode.
# Usage......: run_block.sh [ask|env] <block.sql> [arg...]
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

SCRIPT_NAME=$(basename "$0")
DEMO_DIR="${TDE_DEMO_DIR:-/opt/oracle/demo}"
SQLPLUS="${TDE_SQLPLUS:-${ORACLE_HOME:-}/bin/sqlplus}"

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} [ask|env] <block.sql> [arg...]

  Run a demo block of the lab as SYSDBA. Blocks: block0_start, block1_keystore, block2_restart_closed, block2_open, block3_autologin, block4_keys, dev_import (all .sql)
  ask (default) asks for the keystore password with ACCEPT ... HIDE (needs a terminal),
  env takes it from TDE_KEYSTORE_PWD (lab.env) over stdin.

Options:
  -d, --dry-run   Show what would run, start nothing
  -y, --yes       Accepted for the OraDBA flag set (no prompts here)
      --delete    Accepted for the OraDBA flag set (nothing is deleted)
  -h, --help      Show this help and exit
EOF
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

main() {
    local mode="ask" dry="FALSE" block="" args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help)
                usage
                exit 0
                ;;
            -d | --dry-run) dry="TRUE" ;;
            -y | --yes | --delete) ;;
            ask | env) mode="$1" ;;
            -*)
                usage >&2
                exit 2
                ;;
            *)
                if [[ -z "${block}" ]]; then block="$1"; else args+=("$1"); fi
                ;;
        esac
        shift
    done
    if [[ -z "${block}" ]]; then
        usage >&2
        exit 2
    fi
    [[ "${block}" =~ ^[a-z0-9_]+\.sql$ ]] || die "block '${block}' is not a file name of ${DEMO_DIR}"
    [[ -f "${DEMO_DIR}/${block}" ]] || die "no block ${DEMO_DIR}/${block}"
    if [[ "${mode}" == "env" && -z "${TDE_KEYSTORE_PWD:-}" ]]; then
        die "TDE_KEYSTORE_PWD is not set in the container environment (lab.env) - use ask"
    fi
    if [[ "${mode}" == "ask" && ! -t 0 ]]; then
        die "ask needs a terminal for the hidden password prompt - docker exec -it, or use env"
    fi
    if [[ "${dry}" == "TRUE" ]]; then
        echo "DRY-RUN: ${mode}: sqlplus / as sysdba @${block} ${mode} ${args[*]:-}"
        return 0
    fi
    export ORAENV_ASK=NO
    ORACLE_SID="${ORACLE_SID:-$(ps -eo args= | sed -n 's/^ora_pmon_//p' | head -n 1)}"
    export ORACLE_SID
    cd "${DEMO_DIR}"
    if [[ "${mode}" == "ask" ]]; then
        "${SQLPLUS}" -L / as sysdba "@${block}" ask "${args[@]:-}"
    else
        {
            printf 'DEFINE keystore_pwd = "%s"\n' "${TDE_KEYSTORE_PWD}"
            printf '@%s env %s\n' "${block}" "${args[*]:-}"
            printf 'EXIT\n'
        } | "${SQLPLUS}" -s -L / as sysdba
    fi
}

main "$@"
# --- EOF ----------------------------------------------------------------------
