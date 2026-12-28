#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: lab_copy_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.28
# Revision...: v0.1.0
# Purpose....: Test common/scripts/lab_copy.sh (save/restore of the data directory)
#              on temporary directories - no container. Proves the file logic
#              (dot files, replacement, manifest checks), not a real database
#              copy. make test calls it.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SUT="${REPO_DIR}/common/scripts/lab_copy.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export LAB_COPY_ORADATA="${WORK}/oradata" LAB_COPY_DBCONFIG="${WORK}/dbconfig" LAB_COPY_GOLDEN="${WORK}/golden"
mkdir -p "${LAB_COPY_ORADATA}/FREE" "${LAB_COPY_DBCONFIG}/FREE" "${LAB_COPY_GOLDEN}"
PASS=0 FAIL=0

check() {
    if [[ "$2" == 0 ]]; then
        PASS=$((PASS + 1))
        echo "ok   $1"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL $1"
        sed -e 's/^/     /' "${WORK}/out" >&2
    fi
}
run() { "${SUT}" "$@" >"${WORK}/out" 2>&1 && rc=0 || rc=$?; }

# empty data directory: save refuses
run save
check "save refuses a directory without a database" "$([[ ${rc} == 1 ]] && grep -q 'no database' "${WORK}/out" && echo 0 || echo 1)"

: >"${LAB_COPY_ORADATA}/.FREE.created"
echo datafile-v1 >"${LAB_COPY_ORADATA}/FREE/system01.dbf"
echo spfile-v1 >"${LAB_COPY_DBCONFIG}/FREE/spfileFREE.ora"

run restore
check "restore refuses without a copy" "$([[ ${rc} == 1 ]] && grep -q 'no complete copy' "${WORK}/out" && echo 0 || echo 1)"

run save --dry-run
check "save --dry-run copies nothing" "$([[ ${rc} == 0 && ! -e ${LAB_COPY_GOLDEN}/MANIFEST ]] && echo 0 || echo 1)"

run save
check "save writes the copy and the manifest" "$([[ ${rc} == 0 && -f ${LAB_COPY_GOLDEN}/MANIFEST && -f ${LAB_COPY_GOLDEN}/oradata/.FREE.created && ! -e ${LAB_COPY_GOLDEN}/.new ]] && echo 0 || echo 1)"

# demo state: changed data file, wallet created, extra file, removed spfile
echo datafile-v2 >"${LAB_COPY_ORADATA}/FREE/system01.dbf"
echo new >"${LAB_COPY_ORADATA}/FREE/extra.dbf"
mkdir -p "${LAB_COPY_DBCONFIG}/FREE/wallet/tde"
echo secret >"${LAB_COPY_DBCONFIG}/FREE/wallet/tde/ewallet.p12"
rm "${LAB_COPY_DBCONFIG}/FREE/spfileFREE.ora"

run restore --dry-run
check "restore --dry-run changes nothing" "$([[ ${rc} == 0 && -f ${LAB_COPY_ORADATA}/FREE/extra.dbf ]] && echo 0 || echo 1)"

run restore
ok=1
if [[ ${rc} == 0 && "$(cat "${LAB_COPY_ORADATA}/FREE/system01.dbf")" == datafile-v1 && ! -e "${LAB_COPY_ORADATA}/FREE/extra.dbf" &&
    ! -e "${LAB_COPY_DBCONFIG}/FREE/wallet" && "$(cat "${LAB_COPY_DBCONFIG}/FREE/spfileFREE.ora")" == spfile-v1 &&
    -f "${LAB_COPY_ORADATA}/.FREE.created" ]]; then ok=0; fi
check "restore: data back, extra file and wallet gone, spfile back, dot file kept" "${ok}"

# a damaged copy is not restored
echo junk >"${LAB_COPY_GOLDEN}/oradata/FREE/junk"
echo datafile-v3 >"${LAB_COPY_ORADATA}/FREE/system01.dbf"
run restore
check "restore refuses a copy that does not match its manifest, data untouched" \
    "$([[ ${rc} == 1 && "$(cat "${LAB_COPY_ORADATA}/FREE/system01.dbf")" == datafile-v3 ]] && grep -q 'does not match' "${WORK}/out" && echo 0 || echo 1)"
rm "${LAB_COPY_GOLDEN}/oradata/FREE/junk"

run save
check "a second save replaces the copy" "$([[ ${rc} == 0 && "$(cat "${LAB_COPY_GOLDEN}/oradata/FREE/system01.dbf")" == datafile-v3 ]] && echo 0 || echo 1)"

run --gibts-nicht
check "unknown option exits 2 without running" "$([[ ${rc} == 2 ]] && echo 0 || echo 1)"
run
check "no command exits 2" "$([[ ${rc} == 2 ]] && echo 0 || echo 1)"

echo "${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" == 0 ]]
