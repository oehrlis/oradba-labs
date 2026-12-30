#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_runtime_check.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-30
# Revision...: 0.1.1
# Purpose....: Compare container runtimes (docker, podman, colima) for one lab:
#              facts per runtime, timings of the first create and a later start,
#              result as a Markdown table (docs/runtime-check.md).
# Notes......: - collect: read only. Asks the runtime for version, rootless,
#                image architecture, compose tool, owner of the bind-mounted
#                data in the container and the healthcheck. A value it cannot
#                read is 'SKIP: <reason and command>', never empty.
#              - time create|start: runs 'make up' (start: 'make down' first,
#                no PURGE) with the runtime and measures it. Changes the lab,
#                so it needs --yes (or --dry-run to see the plan). It never
#                removes data - the data directory must be empty for 'create'.
#              - report: prints the table from the stored results.
#              - Installs nothing, uses no sudo, reads no password.
#              - colima uses the docker CLI; the script checks the docker
#                context so Docker Desktop numbers do not land in the colima
#                column.
#              - Results: <out>/<runtime>.kv (tab separated), one file each.
#              - Exit: 0 ok, 1 failure, 2 usage error.
# Usage......: lab_runtime_check.sh collect docker|podman|colima|all [options]
#              lab_runtime_check.sh time docker|podman|colima create|start --yes
#              lab_runtime_check.sh report
# Reference..: https://github.com/oehrlis/oradba-labs, docs/runtime-check.md
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

SCRIPT_NAME=${0##*/}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SCRIPT_NAME SCRIPT_DIR REPO_DIR
readonly ORACLE_UID=54321
readonly DATA_DEST=/opt/oracle/oradata
RUNTIMES="docker podman colima"
MAKE_CMD="${MAKE:-make}"

LAB="base19"
CONTAINER=""
IMAGE=""
OUT_DIR="${LAB_RUNTIME_OUT:-${HOME}/.cache/oradba-labs/runtime-check}"
ASSUME_YES="FALSE"
DRY_RUN="FALSE"

log_info() { echo "INFO: $*" >&2; }
die() {
    echo "ERROR: $*" >&2
    exit "${2:-1}"
}

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} collect docker|podman|colima|all [options]
       ${SCRIPT_NAME} time docker|podman|colima create|start [--yes | --dry-run] [options]
       ${SCRIPT_NAME} report [options]

  collect  Read only: version, rootless, image architecture, compose tool, owner of the
           bind-mounted data, healthcheck. Run it with the lab up on that runtime.
  time     create: 'make up' on an empty data directory (first creation, dbca).
           start : 'make down' (no PURGE), then 'make up' on the existing data.
           Changes the lab - needs --yes. --dry-run prints the plan.
  report   Markdown table of everything collected so far.

Options:
  -l, --lab NAME        Lab (default ${LAB})
  -c, --container NAME  Container (default <lab>-db19)
  -i, --image IMAGE     Image name:tag (default DB19_IMAGE:DB19_VERSION of labs/<lab>/lab.env[.example])
  -o, --out DIR         Result directory (default ${OUT_DIR})
  -y, --yes             Confirm 'time'
  -d, --dry-run         'time': show the plan, change nothing
  -h, --help            Show this help

Environment: LAB_RUNTIME_OUT (result directory), MAKE (make command)

Colima uses the docker CLI: select it for this run only with DOCKER_CONTEXT=colima, or globally with
'docker context use colima' (back: the Docker Desktop context). Note: 'colima start' itself switches the
global context to colima - switch back if other work uses Docker Desktop. The script never switches the
context itself.
EOF
}

# ------------------------------------------------------------------------------
# Result store: one file per runtime, key<TAB>value
# ------------------------------------------------------------------------------
kv_file() { echo "${OUT_DIR}/$1.kv"; }

kv_set() {
    local f tmp
    f=$(kv_file "$1")
    mkdir -p "${OUT_DIR}"
    tmp=$(mktemp "${OUT_DIR}/.kv.XXXXXX")
    if [[ -f "${f}" ]]; then awk -F'\t' -v k="$2" '$1 != k' "${f}" >"${tmp}"; fi
    printf '%s\t%s\n' "$2" "$(printf '%s' "$3" | tr '\n\t' '  ')" >>"${tmp}"
    mv "${tmp}" "${f}"
}

kv_get() {
    local f
    f=$(kv_file "$1")
    [[ -f "${f}" ]] || return 0
    awk -F'\t' -v k="$2" '$1 == k { print substr($0, length(k) + 2) }' "${f}"
}

first_line() { printf '%s\n' "$1" | sed -n '1p'; }

# ------------------------------------------------------------------------------
# Lab configuration (image, data directory) - names only, no password is read
# ------------------------------------------------------------------------------
lab_env_value() {
    local key="$1" f
    for f in "${REPO_DIR}/labs/${LAB}/lab.env" "${REPO_DIR}/labs/${LAB}/lab.env.example"; do
        [[ -f "${f}" ]] || continue
        if grep -q "^${key}=" "${f}"; then
            grep "^${key}=" "${f}" | sed -n '1s/^[^=]*=//p'
            return 0
        fi
    done
    return 0
}

resolve_defaults() {
    [[ -d "${REPO_DIR}/labs/${LAB}" ]] || die "unknown lab '${LAB}' (no labs/${LAB}/)" 2
    [[ -n "${CONTAINER}" ]] || CONTAINER="${LAB}-db19"
    if [[ -z "${IMAGE}" ]]; then
        local img ver
        img=$(lab_env_value DB19_IMAGE)
        ver=$(lab_env_value DB19_VERSION)
        [[ -n "${img}" && -n "${ver}" ]] || die "no DB19_IMAGE/DB19_VERSION in labs/${LAB}/lab.env[.example] - pass --image" 2
        IMAGE="${img}:${ver}"
    fi
}

data_dir() {
    local base
    base=$(lab_env_value LAB_DATA_BASE)
    base="${base:-~/oradba-labs-data}"
    printf '%s\n' "${base/#\~/${HOME}}/${LAB}"
}

# ------------------------------------------------------------------------------
# Runtime -> CLI. colima has no container CLI of its own, it is a docker daemon in a VM.
# ------------------------------------------------------------------------------
cli_for() {
    case "$1" in
        docker | colima) echo docker ;;
        podman) echo podman ;;
        *) die "unknown runtime '$1' - docker, podman or colima" 2 ;;
    esac
}

# docker context check: the docker CLI answers for whatever context is active
context_problem() {
    local runtime="$1" ctx
    [[ "${runtime}" == podman ]] && return 0
    ctx=$(docker context show 2>/dev/null) || return 0
    case "${runtime}:${ctx}" in
        colima:colima*) return 0 ;;
        colima:*) echo "docker context is '${ctx}', not colima - run with DOCKER_CONTEXT=colima (or: docker context use colima)" ;;
        docker:colima*) echo "docker context is '${ctx}' (colima) - run: docker context use <your Docker Desktop context>" ;;
        *) return 0 ;;
    esac
}

# ------------------------------------------------------------------------------
# collect
# ------------------------------------------------------------------------------
collect_one() {
    local rt="$1" cli out rc v ctx_problem
    cli=$(cli_for "${rt}")
    kv_set "${rt}" collected "$(date -u +%Y-%m-%dT%H:%MZ)"
    kv_set "${rt}" host_arch "$(uname -m)"
    kv_set "${rt}" image "${IMAGE}"

    if [[ "${rt}" == colima ]] && ! command -v colima >/dev/null 2>&1; then
        kv_set "${rt}" version "SKIP: colima not installed"
    elif ! command -v "${cli}" >/dev/null 2>&1; then
        kv_set "${rt}" version "SKIP: ${cli} not installed"
    fi
    if ! command -v "${cli}" >/dev/null 2>&1 || { [[ "${rt}" == colima ]] && ! command -v colima >/dev/null 2>&1; }; then
        local k
        for k in rootless image_arch compose bind_owner health; do
            kv_set "${rt}" "${k}" "SKIP: ${rt} not installed"
        done
        log_info "${rt}: not installed - nothing collected"
        return 0
    fi

    # version
    if [[ "${rt}" == colima ]]; then
        out=$(colima version 2>&1) && rc=0 || rc=$?
        v="colima $(printf '%s\n' "${out}" | sed -n 's/^colima version //p' | sed -n '1p')"
        out=$(docker --version 2>&1) && rc=0 || rc=$?
        v="${v}, ${out}"
    else
        out=$("${cli}" --version 2>&1) && rc=0 || rc=$?
        v="${out}"
    fi
    kv_set "${rt}" version "$(first_line "${v}")"

    ctx_problem=$(context_problem "${rt}")
    if [[ -n "${ctx_problem}" ]]; then
        local k
        for k in rootless image_arch bind_owner health; do
            kv_set "${rt}" "${k}" "SKIP: ${ctx_problem}"
        done
        collect_compose "${rt}" "${cli}"
        log_info "${rt}: ${ctx_problem}"
        return 0
    fi

    # rootless
    case "${rt}" in
        podman)
            out=$(podman info --format '{{.Host.Security.Rootless}}' 2>&1) && rc=0 || rc=$?
            if [[ "${rc}" != 0 ]]; then
                kv_set "${rt}" rootless "SKIP: podman info failed ($(first_line "${out}")) - podman machine start?"
            elif [[ "${out}" == true ]]; then
                kv_set "${rt}" rootless yes
            else
                kv_set "${rt}" rootless "no (podman info: ${out})"
            fi
            ;;
        *)
            out=$(docker info --format '{{.SecurityOptions}}' 2>&1) && rc=0 || rc=$?
            if [[ "${rc}" != 0 ]]; then
                kv_set "${rt}" rootless "SKIP: docker info failed ($(first_line "${out}")) - daemon not running?"
            elif [[ "${out}" == *rootless* ]]; then
                kv_set "${rt}" rootless yes
            else
                kv_set "${rt}" rootless "no (daemon runs as root in the VM)"
            fi
            ;;
    esac

    # image architecture
    out=$("${cli}" image inspect --format '{{.Architecture}}' "${IMAGE}" 2>&1) && rc=0 || rc=$?
    if [[ "${rc}" == 0 && -n "${out}" ]]; then
        kv_set "${rt}" image_arch "${out}"
    else
        kv_set "${rt}" image_arch "SKIP: ${IMAGE} not in the ${rt} image store (docker save ${IMAGE} | ${cli} load)"
    fi

    collect_compose "${rt}" "${cli}"
    collect_container "${rt}" "${cli}"
}

collect_compose() {
    local rt="$1" cli="$2" out rc provider ver
    if [[ "${cli}" == podman ]]; then
        out=$(podman compose version 2>&1) && rc=0 || rc=$?
        # podman 6 wraps its provider banner in ANSI codes: strip them before the line filters
        out=$(printf '%s\n' "${out}" | sed $'s/\033\\[[0-9;]*m//g')
        if [[ "${rc}" == 0 ]]; then
            provider=$(printf '%s\n' "${out}" | sed -n 's/.*external compose provider "\([^"]*\)".*/\1/p' | sed -n '1p')
            ver=$(printf '%s\n' "${out}" | grep -v '^>>>>' | grep -v '^[[:space:]]*$' | sed -n '1p')
            kv_set "${rt}" compose "podman compose -> ${provider:+${provider##*/}: }${ver}"
        elif command -v podman-compose >/dev/null 2>&1; then
            kv_set "${rt}" compose "podman compose failed ($(first_line "${out}")); podman-compose found: $(podman-compose --version 2>&1 | sed -n '1p') - labctl.sh calls 'podman compose', not podman-compose"
        else
            kv_set "${rt}" compose "SKIP: no compose tool ($(first_line "${out}"))"
        fi
    else
        out=$(docker compose version 2>&1) && rc=0 || rc=$?
        if [[ "${rc}" == 0 ]]; then
            kv_set "${rt}" compose "docker compose: $(first_line "${out}")"
        else
            kv_set "${rt}" compose "SKIP: docker compose failed ($(first_line "${out}"))"
        fi
    fi
}

collect_container() {
    local rt="$1" cli="$2" out rc state mount health
    out=$("${cli}" inspect --format '{{.State.Status}}' "${CONTAINER}" 2>&1) && rc=0 || rc=$?
    state="${out}"
    if [[ "${rc}" != 0 || "${state}" != running ]]; then
        local why="container ${CONTAINER} not running on ${rt} (${state:-no state})"
        [[ "${rc}" == 0 ]] || why="container ${CONTAINER} not found on ${rt}"
        kv_set "${rt}" bind_owner "SKIP: ${why} - make up LAB=${LAB} COMPOSE=${cli}"
        kv_set "${rt}" health "SKIP: ${why} - make up LAB=${LAB} COMPOSE=${cli}"
        return 0
    fi
    out=$("${cli}" exec "${CONTAINER}" stat -c '%u:%g %U' "${DATA_DEST}" 2>&1) && rc=0 || rc=$?
    if [[ "${rc}" != 0 ]]; then
        kv_set "${rt}" bind_owner "SKIP: stat ${DATA_DEST} in ${CONTAINER} failed ($(first_line "${out}"))"
    else
        mount=$("${cli}" inspect --format '{{range .Mounts}}{{if eq .Destination "'"${DATA_DEST}"'"}}{{.Type}}{{end}}{{end}}' "${CONTAINER}" 2>/dev/null || true)
        local note=""
        [[ "${out%%:*}" == "${ORACLE_UID}" ]] || note=" - expected UID ${ORACLE_UID}"
        [[ "${mount}" == bind ]] || note="${note} - mount type '${mount:-unknown}', not bind"
        kv_set "${rt}" bind_owner "${out} (${mount:-?})${note}"
    fi
    health=$("${cli}" inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${CONTAINER}" 2>&1) && rc=0 || rc=$?
    if [[ "${rc}" != 0 ]]; then
        kv_set "${rt}" health "SKIP: inspect failed ($(first_line "${health}"))"
    elif [[ "${health}" == none ]]; then
        kv_set "${rt}" health "none - runtime reports no healthcheck (compose.yml defines lab_health.sh)"
    else
        kv_set "${rt}" health "${health}"
    fi
}

# ------------------------------------------------------------------------------
# time
# ------------------------------------------------------------------------------
data_present() {
    local d
    d=$(data_dir)
    [[ -d "${d}" ]] && [[ -n "$(ls -A "${d}" 2>/dev/null)" ]]
}

time_run() {
    local rt="$1" phase="$2" cli start end rc=0 secs
    cli=$(cli_for "${rt}")
    command -v "${cli}" >/dev/null 2>&1 || die "${cli} not installed"
    local problem
    problem=$(context_problem "${rt}")
    [[ -z "${problem}" ]] || die "${problem}"
    case "${phase}" in
        create)
            if data_present; then
                die "data directory $(data_dir) is not empty - this would measure a start, not a create. Remove it yourself: make down LAB=${LAB} PURGE=1"
            fi
            ;;
        start)
            data_present || die "no data in $(data_dir) - measure 'create' first"
            ;;
        *) die "phase: create or start" 2 ;;
    esac
    echo "Plan (${rt}, ${phase}):"
    [[ "${phase}" == start ]] && echo "  1. ${MAKE_CMD} -C ${REPO_DIR} down LAB=${LAB} COMPOSE=${cli}   (no PURGE)"
    echo "  $([[ ${phase} == start ]] && echo 2 || echo 1). ${MAKE_CMD} -C ${REPO_DIR} up LAB=${LAB} COMPOSE=${cli}   (timed; includes baseline and verify)"
    if [[ "${DRY_RUN}" == TRUE ]]; then
        echo "dry run - nothing done"
        return 0
    fi
    [[ "${ASSUME_YES}" == TRUE ]] || die "this changes lab ${LAB} - pass --yes (or --dry-run for the plan only)" 2
    if [[ "${phase}" == start ]]; then
        "${MAKE_CMD}" -C "${REPO_DIR}" down LAB="${LAB}" COMPOSE="${cli}" || die "make down failed - start not measured"
    fi
    start=$(date +%s)
    "${MAKE_CMD}" -C "${REPO_DIR}" up LAB="${LAB}" COMPOSE="${cli}" || rc=$?
    end=$(date +%s)
    secs=$((end - start))
    if [[ "${rc}" == 0 ]]; then
        kv_set "${rt}" "${phase}_s" "${secs}"
        log_info "${rt} ${phase}: ${secs} s"
    else
        kv_set "${rt}" "${phase}_s" "FAIL: make up exit ${rc} after ${secs} s"
        die "make up failed (exit ${rc}) after ${secs} s - recorded as FAIL"
    fi
}

# ------------------------------------------------------------------------------
# report
# ------------------------------------------------------------------------------
fmt_secs() {
    local v="$1"
    case "${v}" in
        '') echo "not measured" ;;
        *[!0-9]*) echo "${v}" ;;
        *) if [[ "${v}" -ge 60 ]]; then echo "$((v / 60)) min $((v % 60)) s"; else echo "${v} s"; fi ;;
    esac
}

cell() {
    local v
    v="${1:-not collected}"
    printf '%s' "${v//|/\\|}"
}

report() {
    local rt key label row v
    echo "| Item | docker | podman | colima |"
    echo "| --- | --- | --- | --- |"
    for key in version rootless image_arch host_arch compose bind_owner health create_s start_s collected; do
        case "${key}" in
            version) label="Version" ;;
            rootless) label="Rootless" ;;
            image_arch) label="Image architecture" ;;
            host_arch) label="Host architecture" ;;
            compose) label="Compose tool" ;;
            bind_owner) label="Bind-mount owner in container (${DATA_DEST})" ;;
            health) label="Healthcheck" ;;
            create_s) label="First creation (make up, empty data)" ;;
            start_s) label="Later start (make down, make up)" ;;
            collected) label="Collected (UTC)" ;;
        esac
        row="| ${label} |"
        for rt in ${RUNTIMES}; do
            v=$(kv_get "${rt}" "${key}")
            case "${key}" in
                create_s | start_s) v=$(fmt_secs "${v}") ;;
            esac
            row="${row} $(cell "${v}") |"
        done
        echo "${row}"
    done
}

# ------------------------------------------------------------------------------
# main
# ------------------------------------------------------------------------------
main() {
    local cmd="" args=() rt phase=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help)
                usage
                exit 0
                ;;
            -l | --lab)
                [[ $# -ge 2 ]] || die "$1 needs a value" 2
                LAB="$2"
                shift 2
                ;;
            -c | --container)
                [[ $# -ge 2 ]] || die "$1 needs a value" 2
                CONTAINER="$2"
                shift 2
                ;;
            -i | --image)
                [[ $# -ge 2 ]] || die "$1 needs a value" 2
                IMAGE="$2"
                shift 2
                ;;
            -o | --out)
                [[ $# -ge 2 ]] || die "$1 needs a value" 2
                OUT_DIR="$2"
                shift 2
                ;;
            -y | --yes)
                ASSUME_YES="TRUE"
                shift
                ;;
            -d | --dry-run)
                DRY_RUN="TRUE"
                shift
                ;;
            -*)
                usage >&2
                die "unknown option: $1" 2
                ;;
            *)
                args+=("$1")
                shift
                ;;
        esac
    done
    [[ ${#args[@]} -gt 0 ]] || {
        usage >&2
        exit 2
    }
    cmd="${args[0]}"
    case "${cmd}" in
        collect)
            [[ ${#args[@]} -eq 2 ]] || die "collect needs one runtime: docker, podman, colima or all" 2
            resolve_defaults
            if [[ "${args[1]}" == all ]]; then
                for rt in ${RUNTIMES}; do collect_one "${rt}"; done
            else
                cli_for "${args[1]}" >/dev/null
                collect_one "${args[1]}"
            fi
            ;;
        time)
            [[ ${#args[@]} -eq 3 ]] || die "time needs a runtime and a phase: ${SCRIPT_NAME} time podman create|start --yes" 2
            cli_for "${args[1]}" >/dev/null
            phase="${args[2]}"
            resolve_defaults
            time_run "${args[1]}" "${phase}"
            ;;
        report)
            [[ ${#args[@]} -eq 1 ]] || die "report takes no argument" 2
            report
            ;;
        *)
            usage >&2
            die "unknown command: ${cmd}" 2
            ;;
    esac
}

main "$@"
# --- EOF ----------------------------------------------------------------------
