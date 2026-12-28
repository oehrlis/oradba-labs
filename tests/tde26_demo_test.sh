#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: tde26_demo_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.28
# Revision...: v0.1.0
# Purpose....: Test labs/tde26/demo/run_block.sh with a stand-in for sqlplus: the
#              keystore password reaches sqlplus on stdin only (never argv, never
#              the output), refusals, and static checks of the SQL blocks (no
#              password literal, every password statement uses the substitution
#              variable). The SQL itself is not run - that needs the lab. make
#              test calls it.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly DEMO="${REPO_DIR}/labs/tde26/demo"
readonly SUT="${DEMO}/run_block.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin"
export FAKE_ARGV="${WORK}/argv" FAKE_STDIN="${WORK}/stdin"
SECRET="stage-wall-piano-lantern"
PASS=0 FAIL=0

cat >"${WORK}/bin/sqlplus" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${FAKE_ARGV}"
cat >"${FAKE_STDIN}"
echo "stub sqlplus ran"
FAKE
chmod +x "${WORK}/bin/sqlplus"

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
run() {
    : >"${FAKE_ARGV}"
    : >"${FAKE_STDIN}"
    TDE_SQLPLUS="${WORK}/bin/sqlplus" TDE_DEMO_DIR="${DEMO}" ORACLE_SID=FREE "$@" >"${WORK}/out" 2>&1 </dev/null && rc=0 || rc=$?
}
not() { ! "$@"; }
b2i() { if "$@"; then echo 0; else echo 1; fi; }

TDE_KEYSTORE_PWD="${SECRET}" run "${SUT}" env block1_keystore.sql
check "env: sqlplus runs, exit 0" "$([[ ${rc} == 0 ]] && grep -q 'stub sqlplus ran' "${WORK}/out" && echo 0 || echo 1)"
check "env: password not in argv" "$(b2i not grep -qF "${SECRET}" "${FAKE_ARGV}")"
check "env: password not in the output" "$(b2i not grep -qF "${SECRET}" "${WORK}/out")"
check "env: password on stdin, followed by the block call with mode env and EXIT" \
    "$(grep -qF "DEFINE keystore_pwd = \"${SECRET}\"" "${FAKE_STDIN}" && grep -q '^@block1_keystore.sql env' "${FAKE_STDIN}" && grep -q '^EXIT$' "${FAKE_STDIN}" && echo 0 || echo 1)"
check "env: no file with the password in the demo directory" "$(b2i not grep -rqF "${SECRET}" "${DEMO}")"

TDE_KEYSTORE_PWD="${SECRET}" run "${SUT}" env block3_autologin.sql local
check "env: extra argument reaches the block after the mode" "$(b2i grep -q '^@block3_autologin.sql env local' "${FAKE_STDIN}")"

TDE_KEYSTORE_PWD="" run "${SUT}" env block1_keystore.sql
check "env without TDE_KEYSTORE_PWD is refused, sqlplus not started" \
    "$([[ ${rc} == 1 && ! -s ${FAKE_STDIN} ]] && grep -q 'TDE_KEYSTORE_PWD is not set' "${WORK}/out" && echo 0 || echo 1)"

run "${SUT}" ask block1_keystore.sql
check "ask without a terminal is refused, sqlplus not started" \
    "$([[ ${rc} == 1 && ! -s ${FAKE_STDIN} ]] && grep -q 'needs a terminal' "${WORK}/out" && echo 0 || echo 1)"

TDE_KEYSTORE_PWD="${SECRET}" run "${SUT}" env ../block1_keystore.sql
check "a path instead of a block name is refused" "$([[ ${rc} == 1 && ! -s ${FAKE_STDIN} ]] && echo 0 || echo 1)"
TDE_KEYSTORE_PWD="${SECRET}" run "${SUT}" env block9_nothing.sql
check "a missing block is refused" "$([[ ${rc} == 1 && ! -s ${FAKE_STDIN} ]] && grep -q 'no block' "${WORK}/out" && echo 0 || echo 1)"
run "${SUT}" --gibts-nicht
check "unknown option exits 2, nothing started" "$([[ ${rc} == 2 && ! -s ${FAKE_STDIN} ]] && echo 0 || echo 1)"
TDE_KEYSTORE_PWD="${SECRET}" run "${SUT}" env block1_keystore.sql --dry-run
check "--dry-run starts nothing" "$([[ ${rc} == 0 && ! -s ${FAKE_STDIN} ]] && grep -q DRY-RUN "${WORK}/out" && echo 0 || echo 1)"

# --- static checks of the SQL blocks
bad=$(grep -nEi "identified by +['\"][^&]" "${DEMO}"/*.sql || true)
check "no password literal in any block (IDENTIFIED BY only with the substitution variable)" "$([[ -z "${bad}" ]] && echo 0 || echo 1)"
bad=$(grep -nEi 'identified by' "${DEMO}"/*.sql | grep -v '&&keystore_pwd' || true)
check "every IDENTIFIED BY uses &&keystore_pwd" "$([[ -z "${bad}" ]] && echo 0 || echo 1)"
bad=$(grep -nEi '^[[:space:]]*(spool|set echo on|define keystore_pwd)' "${DEMO}"/*.sql || true)
check "no SPOOL, no ECHO ON, no DEFINE of the password in a block" "$([[ -z "${bad}" ]] && echo 0 || echo 1)"
bad=$(grep -L 'UNDEFINE keystore_pwd' "${DEMO}"/block1_keystore.sql "${DEMO}"/block2_open.sql "${DEMO}"/block3_autologin.sql "${DEMO}"/block4_keys.sql || true)
check "every block that uses the password undefines it" "$([[ -z "${bad}" ]] && echo 0 || echo 1)"
check "lab.env.example: the keystore password is generated (CHANGE_ME)" \
    "$(b2i grep -q '^TDE_KEYSTORE_PWD=CHANGE_ME' "${REPO_DIR}/labs/tde26/lab.env.example")"

echo "${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" == 0 ]]
