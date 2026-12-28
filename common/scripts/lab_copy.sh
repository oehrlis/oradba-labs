#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_copy.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-28
# Version....: 0.3.0
# Purpose....: Cold copy of a lab database: save the finished data directory,
#              later put it back (reset of a lab without flashback, tde26).
# Notes......: - Runs in a ONE-OFF container started by labctl.sh (make golden,
#                make reset): same image and bind mounts as the lab service,
#                plus the copy directory at /opt/oracle/golden. The database
#                container is stopped before - labctl.sh checks that it ended
#                with exit code 0 (clean shutdown). Nothing here talks to a
#                database.
#              - Copies two directories: /opt/oracle/oradata (datafiles,
#                controlfile, spfile, redo) and /opt/oracle/dbconfig (network
#                files, WALLET_ROOT with the keystore). Flashback cannot undo
#                what lives there; a copy of both can.
#              - save: copy to a new directory next to the old one, manifest
#                last, then swap - an aborted save leaves the old copy intact.
#              - restore: needs the manifest, empties both directories, copies
#                back, compares the number of files with the manifest.
#              - cp -a keeps owner (oracle, UID 54321), mode and times; the
#                container runs as root for that reason (host-side tool).
# Usage......: lab_copy.sh save|restore [--dry-run]
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
# CHANGE LOG:
# 2026-12-28  oes  Initial release (save, restore, manifest)          0.3.0
# ------------------------------------------------------------------------------
set -euo pipefail

SCRIPT_NAME=$(basename "$0")
ORADATA="${LAB_COPY_ORADATA:-/opt/oracle/oradata}"
DBCONFIG="${LAB_COPY_DBCONFIG:-/opt/oracle/dbconfig}"
GOLDEN="${LAB_COPY_GOLDEN:-/opt/oracle/golden}"
DRY_RUN="FALSE"

log_info() { echo "$(date '+%Y-%m-%d %H:%M:%S') INFO  ${SCRIPT_NAME}: $*"; }
die() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') ERROR ${SCRIPT_NAME}: $*" >&2
    exit 1
}

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} save|restore [--dry-run] [--help]

  Cold copy of the lab data directory (oradata + dbconfig) to ${GOLDEN} and back.
  Meant for the one-off container of labctl.sh (make golden / make reset), database stopped.

Options:
  -d, --dry-run   Show what would be copied, change nothing
  -h, --help      Show this help and exit
EOF
}

# number of entries below a directory (files, directories, links; dot files included)
count_entries() { find "$1" -mindepth 1 | wc -l | tr -d '[:space:]'; }

# ------------------------------------------------------------------------------
# Function: do_save
# Purpose.: oradata + dbconfig -> GOLDEN/oradata + GOLDEN/dbconfig, manifest last
# ------------------------------------------------------------------------------
do_save() {
    local new="${GOLDEN}/.new" n_data n_conf
    [[ -d "${ORADATA}" && -d "${DBCONFIG}" ]] || die "${ORADATA} or ${DBCONFIG} not mounted"
    compgen -G "${ORADATA}/.*.created" >/dev/null || die "no database in ${ORADATA} (no .<SID>.created) - make up first"
    n_data=$(count_entries "${ORADATA}")
    n_conf=$(count_entries "${DBCONFIG}")
    log_info "save: ${n_data} entries in oradata, ${n_conf} in dbconfig"
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would copy both to ${GOLDEN} (replacing the previous copy)"
        return 0
    fi
    [[ -d "${GOLDEN}" ]] || die "${GOLDEN} not mounted"
    rm -rf "${new}"
    mkdir -p "${new}/oradata" "${new}/dbconfig"
    cp -a "${ORADATA}/." "${new}/oradata/"
    cp -a "${DBCONFIG}/." "${new}/dbconfig/"
    [[ "$(count_entries "${new}/oradata")" == "${n_data}" && "$(count_entries "${new}/dbconfig")" == "${n_conf}" ]] ||
        die "copy incomplete (entry counts differ) - old copy kept"
    printf 'date=%s\noradata=%s\ndbconfig=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${n_data}" "${n_conf}" >"${new}/MANIFEST"
    rm -rf "${GOLDEN}/oradata" "${GOLDEN}/dbconfig" "${GOLDEN}/MANIFEST"
    mv "${new}/oradata" "${new}/dbconfig" "${new}/MANIFEST" "${GOLDEN}/"
    rmdir "${new}"
    log_info "save: done ($(sed -n 's/^date=//p' "${GOLDEN}/MANIFEST"))"
}

# ------------------------------------------------------------------------------
# Function: do_restore
# Purpose.: GOLDEN/oradata + GOLDEN/dbconfig -> oradata + dbconfig (both emptied first)
# ------------------------------------------------------------------------------
do_restore() {
    local n_data n_conf
    [[ -f "${GOLDEN}/MANIFEST" && -d "${GOLDEN}/oradata" && -d "${GOLDEN}/dbconfig" ]] ||
        die "no complete copy in ${GOLDEN} (MANIFEST, oradata, dbconfig) - make golden first"
    n_data=$(sed -n 's/^oradata=//p' "${GOLDEN}/MANIFEST")
    n_conf=$(sed -n 's/^dbconfig=//p' "${GOLDEN}/MANIFEST")
    [[ "${n_data}" =~ ^[0-9]+$ && "${n_conf}" =~ ^[0-9]+$ ]] || die "MANIFEST unreadable"
    [[ "$(count_entries "${GOLDEN}/oradata")" == "${n_data}" && "$(count_entries "${GOLDEN}/dbconfig")" == "${n_conf}" ]] ||
        die "the copy in ${GOLDEN} does not match its MANIFEST - not restoring"
    [[ -d "${ORADATA}" && -d "${DBCONFIG}" ]] || die "${ORADATA} or ${DBCONFIG} not mounted"
    log_info "restore: copy of $(sed -n 's/^date=//p' "${GOLDEN}/MANIFEST"), ${n_data} + ${n_conf} entries"
    if [[ "${DRY_RUN}" == "TRUE" ]]; then
        log_info "DRY-RUN: would empty ${ORADATA} and ${DBCONFIG} and copy the saved state back"
        return 0
    fi
    find "${ORADATA}" -mindepth 1 -delete
    find "${DBCONFIG}" -mindepth 1 -delete
    cp -a "${GOLDEN}/oradata/." "${ORADATA}/"
    cp -a "${GOLDEN}/dbconfig/." "${DBCONFIG}/"
    [[ "$(count_entries "${ORADATA}")" == "${n_data}" && "$(count_entries "${DBCONFIG}")" == "${n_conf}" ]] ||
        die "restored directories differ from the copy (entry counts) - do not start the lab, run make reset again"
    log_info "restore: done"
}

main() {
    local cmd=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help)
                usage
                exit 0
                ;;
            -d | --dry-run) DRY_RUN="TRUE" ;;
            save | restore) cmd="$1" ;;
            *)
                usage >&2
                exit 2
                ;;
        esac
        shift
    done
    case "${cmd}" in
        save) do_save ;;
        restore) do_restore ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
}

main "$@"
# --- EOF ----------------------------------------------------------------------
