#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: entra_lab_setup_test.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.25
# Revision...: v0.1.0
# Purpose....: Test scripts/entra_lab_setup.sh with stand-ins for az and op
#              (no tenant, no network). make test calls it.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SUT="${REPO_DIR}/scripts/entra_lab_setup.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin"
export FAKE_LOG="${WORK}/calls.log" FAKE_STDIN="${WORK}/stdin.log"
export ENTRA_TENANT_ID="tenant-test" ENTRA_DOMAIN="lab.example.test" OP_VAULT="vault-test"
export FAKE_TENANT="tenant-test"

# stand-in az: logs argv; answers from FAKE_EXISTING (1 = lab objects exist)
cat > "${WORK}/bin/az" <<'FAKE'
#!/usr/bin/env bash
echo "az $*" >> "${FAKE_LOG}"
ex="${FAKE_EXISTING:-0}"
case "$*" in
    "account show"*) echo "${FAKE_TENANT}" ;;
    *addPassword*) echo "SECRET-VALUE-XYZ" ;;
    "rest --method post --url "*/users*) echo "user-new" ;;
    "rest --method post"*) ;;
    "rest --method patch"*) ;;
    "rest --method delete"*) ;;
    *oauth2PermissionGrants*) [[ "${ex}" == 1 ]] && echo "grant-1" ;;
    *"| length(@)"*) [[ "${ex}" == 1 ]] && echo 1 || echo 0 ;;
    *"appRoleAssignedTo"*"value[].id"*) [[ "${ex}" == 1 ]] && echo "assign-1" ;;
    "ad app list"*) [[ "${ex}" == 1 ]] && echo "app-existing" ;;
    "ad app create"*) echo "app-new" ;;
    "ad app show"*"oauth2PermissionScopes"*) [[ "${ex}" == 1 ]] && echo "scope-1" ;;
    "ad app show"*"appRoles"*) [[ "${ex}" == 1 ]] && echo "role-1" ;;
    "ad app show"*) echo "obj-1" ;;
    "ad sp list"*) [[ "${ex}" == 1 ]] && echo "sp-existing" ;;
    "ad sp create"*) echo "sp-new" ;;
    "ad user list"*) [[ "${ex}" == 1 ]] && echo "user-existing" ;;
    "ad group list"*) [[ "${ex}" == 1 ]] && echo "grp-existing" ;;
    "ad group create"*) echo "grp-new" ;;
    "ad group member check"*) [[ "${ex}" == 1 ]] && echo true || echo false ;;
esac
exit 0
FAKE
# stand-in op: logs argv, stdin goes to a separate file
cat > "${WORK}/bin/op" <<'FAKE'
#!/usr/bin/env bash
echo "op $*" >> "${FAKE_LOG}"
case "$1 $2" in
    "item create") { echo "--- item"; cat; } >> "${FAKE_STDIN}" ;;
    "item get") [[ "${FAKE_EXISTING:-0}" == 1 ]] || exit 1 ;;
esac
exit 0
FAKE
chmod +x "${WORK}/bin/az" "${WORK}/bin/op"
export PATH="${WORK}/bin:${PATH}"

FAILED=0
PASSED=0
ok() { PASSED=$((PASSED + 1)); echo "ok   - $1"; }
fail() { FAILED=$((FAILED + 1)); echo "FAIL - $1" >&2; }
reset_logs() { : > "${FAKE_LOG}"; : > "${FAKE_STDIN}"; }
# run SUT: sets RC and OUT (stdout+stderr), exit code read without a pipe
run() {
    reset_logs
    set +e
    OUT="$("${SUT}" "$@" 2>&1)"
    RC=$?
    set -e
}
writes() { grep -cE '^az (rest --method (post|patch|delete)|ad (app|sp|user|group) (create|delete|update)|ad group member add)|^op item (create|delete)' "${FAKE_LOG}" || true; }

run --bogus
if [[ ${RC} -eq 2 && "${OUT}" == *"unknown option"* ]]; then ok "unknown switch is an error (exit 2)"; else fail "unknown switch: rc=${RC}"; fi

run --help
if [[ ${RC} -eq 0 && "${OUT}" == *"--dry-run"* ]]; then ok "--help"; else fail "--help rc=${RC}"; fi

FAKE_EXISTING=1 run --delete
if [[ ${RC} -ne 0 && "${OUT}" == *"--yes"* && ! -s "${FAKE_LOG}" ]]; then ok "--delete without --yes refused, no call made"; else fail "--delete without --yes: rc=${RC}"; fi

FAKE_TENANT=other-tenant run
if [[ ${RC} -ne 0 && "${OUT}" == *"another tenant"* && "$(writes)" == 0 ]]; then ok "wrong tenant aborts"; else fail "wrong tenant: rc=${RC}"; fi

reset_logs
set +e
OUT="$(env -u ENTRA_DOMAIN "${SUT}" 2>&1)"
RC=$?
set -e
if [[ ${RC} -ne 0 && "${OUT}" == *"ENTRA_DOMAIN"* ]]; then ok "missing ENTRA_DOMAIN is an error"; else fail "missing domain: rc=${RC}"; fi

FAKE_EXISTING=0 run --dry-run
if [[ ${RC} -eq 0 && "$(writes)" == 0 && "${OUT}" == *"would create DB app"* ]]; then ok "--dry-run on empty tenant: plan, no write"; else fail "dry-run empty: rc=${RC} writes=$(writes)"; fi

FAKE_EXISTING=1 run --dry-run
if [[ ${RC} -eq 0 && "$(writes)" == 0 && "${OUT}" != *"would "* && "${OUT}" == *"exists"* ]]; then ok "--dry-run on existing tenant: only 'exists' lines"; else fail "dry-run existing: rc=${RC}"; echo "${OUT}" >&2; fi

FAKE_EXISTING=0 ENTRA_IDS_FILE="${WORK}/ids.env" run
if [[ ${RC} -eq 0 && "$(writes)" -gt 5 && -s "${WORK}/ids.env" ]] && grep -q '^ENTRA_DB_APP_ID=app-new$' "${WORK}/ids.env" \
    && grep -q '^ENTRA_USER_EXCLUSIVE=luke.skywalker@lab.example.test$' "${WORK}/ids.env"; then ok "run on empty tenant creates objects, writes lab.env lines"; else fail "run empty: rc=${RC}"; echo "${OUT}" >&2; fi
if [[ "$(stat -f %Lp "${WORK}/ids.env" 2> /dev/null || stat -c %a "${WORK}/ids.env")" == 600 ]]; then ok "ids file mode 600"; else fail "ids file mode"; fi

if ! grep -qE 'Aa1!|SECRET-VALUE-XYZ' "${FAKE_LOG}" && ! grep -qE 'Aa1!|SECRET-VALUE-XYZ' <<< "${OUT}"; then ok "no secret in argv or output"; else fail "secret leaked in argv/output"; fi
if grep -q 'SECRET-VALUE-XYZ' "${FAKE_STDIN}" && grep -q 'Aa1!' "${FAKE_STDIN}"; then ok "secrets reach 1Password via stdin"; else fail "secrets not on op stdin"; fi

FAKE_EXISTING=1 run
if [[ ${RC} -eq 0 && "$(writes)" -le 3 && "${OUT}" != *"created user"* && "${OUT}" != *"created client secret"* ]]; then ok "second run: nothing created (only idempotent re-apply)"; else fail "idempotency: rc=${RC} writes=$(writes)"; echo "${OUT}" >&2; fi

FAKE_EXISTING=1 run --delete --yes
if [[ ${RC} -eq 0 && "${OUT}" == *"deleted app "* && "${OUT}" == *"deleted user "* && "${OUT}" == *"deleted 1Password item"* && "${OUT}" != *"nothing to delete"* ]]; then ok "--delete --yes removes objects"; else fail "delete: rc=${RC}"; echo "${OUT}" >&2; fi
# order: assignments, users, group, SPs, apps
a="$(grep -n 'appRoleAssignedTo/' "${FAKE_LOG}" | head -n 1 | cut -d: -f1)"
u="$(grep -n 'ad user delete' "${FAKE_LOG}" | head -n 1 | cut -d: -f1)"
p="$(grep -n 'ad sp delete' "${FAKE_LOG}" | head -n 1 | cut -d: -f1)"
d="$(grep -n 'ad app delete' "${FAKE_LOG}" | head -n 1 | cut -d: -f1)"
if [[ -n "${a}" && -n "${u}" && -n "${p}" && -n "${d}" && ${a} -lt ${u} && ${u} -lt ${p} && ${p} -lt ${d} ]]; then ok "delete order: assignments, users, SPs, apps"; else fail "delete order ${a:-} ${u:-} ${p:-} ${d:-}"; fi

FAKE_EXISTING=1 run --delete --dry-run
if [[ ${RC} -eq 0 && "$(writes)" == 0 && "${OUT}" == *"would delete"* ]]; then ok "--delete --dry-run changes nothing"; else fail "delete dry-run: rc=${RC}"; fi

FAKE_EXISTING=0 run --delete --yes
if [[ ${RC} -eq 0 && "${OUT}" == *"nothing to delete"* && "$(writes)" == 0 ]]; then ok "second delete: nothing to delete"; else fail "delete empty: rc=${RC}"; fi

echo "entra_lab_setup_test: ${PASSED} passed, ${FAILED} failed"
[[ ${FAILED} -eq 0 ]]
