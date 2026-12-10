#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: run_variants.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.09
# Revision...: v0.1.0
# Purpose....: PQC evidence run, host side - run every variant of a variants
#              file through tls_probe.sh in a container, copy the pcaps back
#              and decode them with tls_groups.py.
# Notes......: Variants file: one line per test, fields separated by '|':
#              label|alias|port|client_dir|server params|client params[|listener.ora params]
#              (parameters separated by ';'). Lines starting with # are skipped.
# Usage......: run_variants.sh CONTAINER VARIANTS_FILE [--dry-run] [--help]
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HERE
DRY_RUN=false

usage() {
    echo "Usage: ${0##*/} CONTAINER VARIANTS_FILE [--dry-run] [--help]"
    exit "${1:-0}"
}

main() {
    local args=() container file label alias port cdir srv cli lsnr
    for a in "$@"; do
        case "${a}" in
            --dry-run) DRY_RUN=true ;;
            -h | --help) usage 0 ;;
            *) args+=("${a}") ;;
        esac
    done
    [[ ${#args[@]} -eq 2 ]] || usage 1
    container="${args[0]}"
    file="${args[1]}"
    [[ -s "${file}" ]] || { echo "ERROR: ${file} missing or empty" >&2; exit 1; }
    mkdir -p "${HERE}/pcap"
    docker cp -q "${HERE}/tls_probe.sh" "${container}:/tmp/tls_probe.sh"

    while IFS='|' read -r label alias port cdir srv cli lsnr <&3; do
        [[ -z "${label}" || "${label}" == \#* ]] && continue
        if [[ "${DRY_RUN}" == true ]]; then
            echo "INFO: dry run - ${label}: ${alias}:${port} server '${srv}' client '${cli}'"
            continue
        fi
        docker exec "${container}" bash /tmp/tls_probe.sh -l "${label}" -a "${alias}" -p "${port}" \
            -c "${cdir}" -s "${srv}" -k "${cli}" -L "${lsnr:-}" < /dev/null
        docker cp -q "${container}:/tmp/pqc/${label}.pcap" "${HERE}/pcap/${label}.pcap" < /dev/null
        python3 -I "${HERE}/tls_groups.py" "${HERE}/pcap/${label}.pcap"
        echo
    done 3< "${file}"
}

main "$@"
