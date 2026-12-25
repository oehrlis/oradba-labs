#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lib_assess.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.02
# Revision...: v1.1.0
# Purpose....: Shared helpers for the assessment tools inside the container
#              (run_dbsat.sh) and on the host (lab_dbsat.sh): newest zip,
#              dangling symlinks, DBSAT release of a zip, environment without
#              secret-like variables.
# Notes......: - Sourced from the directory of the calling script, not
#                executed. Runs in bash 3.2 (macOS host) and 4.4 (container).
#              - Ported from oracle-free-labs v1.8.0.
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
# shellcheck disable=SC2034 # SCRUB_ENV and SCRUB_NAMES are used by the sourcing scripts
set -euo pipefail

# ------------------------------------------------------------------------------
# Function...: newest_zip
# Purpose....: Print the newest readable regular file in DIR ($1) matching
#              GLOB ($2), symlinks followed; empty if none
# ------------------------------------------------------------------------------
newest_zip() {
    local dir="$1" glob="$2" zip="" f
    for f in "${dir}"/${glob}; do
        if [[ -f "${f}" && -r "${f}" && "${f}" -nt "${zip:-/nonexistent}" ]]; then
            zip="${f}"
        fi
    done
    echo "${zip}"
}

# ------------------------------------------------------------------------------
# Function...: dangling_links
# Purpose....: Print the file names of dangling symlinks in DIR ($1) matching
#              GLOB ($2), one per line - a host symlink is not visible
#              through a bind mount
# ------------------------------------------------------------------------------
dangling_links() {
    local dir="$1" glob="$2" f
    for f in "${dir}"/${glob}; do
        if [[ -L "${f}" && ! -e "${f}" ]]; then
            echo "${f##*/}"
        fi
    done
}

# ------------------------------------------------------------------------------
# Function...: dbsat_zip_version
# Purpose....: Print the DBSAT release (e.g. 4.3, 26.1) of zip $1, read from
#              the banner of its launcher ("... Assessment Tool version 26.1
#              (Dec 2026)"); empty if the launcher or the banner is missing.
# Notes......: The launcher is dbsat at the top (26.x and releases before
#              4.x) or dbsat/dbsat (4.x). awk reads the whole stream: no
#              SIGPIPE for unzip under pipefail.
# ------------------------------------------------------------------------------
dbsat_zip_version() {
    local zip="$1" entry
    entry="$(unzip -Z1 "${zip}" 2> /dev/null | grep -xE '(dbsat/)?dbsat' | head -1 || true)"
    if [[ -z "${entry}" ]]; then
        return 0
    fi
    unzip -p "${zip}" "${entry}" 2> /dev/null | awk '
        !v && match($0, /Assessment Tool version [0-9]+(\.[0-9]+)+/) { v = substr($0, RSTART + 24, RLENGTH - 24) }
        END { print v }' || true
}

# ------------------------------------------------------------------------------
# Function...: scrub_env
# Purpose....: Fill SCRUB_ENV with env -u options for every secret-like
#              variable of this process and SCRUB_NAMES with their names
#              (" A B", empty if none). The assessment tools need none of
#              them - dbsat collect writes its process environment into the
#              collection JSON, ORACLE_PWD and the SECLAB_*_PWD values would
#              land there in clear text; CIS-CAT gets the DB password in
#              its -cfg file. Run the tool with: env "${SCRUB_ENV[@]}" ...
# ------------------------------------------------------------------------------
scrub_env() {
    local v
    SCRUB_ENV=()
    SCRUB_NAMES=""
    for v in $(compgen -e); do
        case "${v}" in
            PWD | OLDPWD) ;;
            *PWD* | *PASSW* | *SECRET* | *TOKEN*)
                SCRUB_ENV+=(-u "${v}")
                SCRUB_NAMES+=" ${v}"
                ;;
        esac
    done
}
# ------------------------------------------------------------------------------
# Function...: check_no_secrets
# Purpose....: Fail if a collection file is missing, empty or contains the value
#              of a secret-like variable of this process (the ones scrub_env
#              removed, plus the DBSAT password variable given as $2).
#              Prints the file name only, never a value. Values shorter than
#              6 characters are skipped (would match everything) - named.
# Usage......: check_no_secrets <file> [<password variable name>]
# Returns....: 0 clean, 1 file missing/empty, 2 secret found
# ------------------------------------------------------------------------------
check_no_secrets() {
    local file="$1" pwvar="${2:-}" v val patterns="" n=0
    if [[ ! -s "${file}" ]]; then
        echo "ERROR: collection ${file} is missing or empty - secret check not possible" >&2
        return 1
    fi
    for v in $(compgen -e) ${pwvar}; do
        case "${v}" in
            PWD | OLDPWD) continue ;;
            "${pwvar}" | *PWD* | *PASSW* | *SECRET* | *TOKEN*) ;;
            *) continue ;;
        esac
        val="${!v:-}"
        if [[ -z "${val}" || "${val}" == *$'\n'* ]]; then
            continue
        fi
        if [[ ${#val} -lt 6 ]]; then
            echo "WARN: secret check skips ${v} (value shorter than 6 characters)" >&2
            continue
        fi
        patterns+="${val}"$'\n'
        n=$((n + 1))
    done
    if [[ ${n} -eq 0 ]]; then
        echo "WARN: secret check of ${file}: no secret-like variable with a value to look for" >&2
        return 0
    fi
    if grep -qF -f <(printf '%s' "${patterns}") -- "${file}"; then
        echo "ERROR: ${file} contains the value of a secret-like variable - do not share or keep it" >&2
        return 2
    fi
    echo "INFO: secret check of ${file}: clean (${n} value(s) searched)"
}
# - EOF ------------------------------------------------------------------------
