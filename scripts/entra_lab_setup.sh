#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: entra_lab_setup.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.25
# Revision...: v0.1.0
# Purpose....: Idempotent setup (and removal) of the Entra ID side of the seclab
#              Entra test: DB app with App Roles, public client app, service
#              principal, two users, group, role assignments.
# Notes......: - Runs on the host (Mac) with az (logged in as admin of the LAB
#                tenant), op and jq - not in a container.
#              - Every object is looked up by display name / UPN first;
#                existing objects are reported, never duplicated.
#              - --dry-run reads the tenant (lookups) but changes nothing.
#              - --delete removes everything this script creates and needs
#                --yes (no prompt). 1Password items go with it.
#              - Secrets never appear on a command line: Graph bodies with
#                passwords are 600 temp files, 1Password gets stdin only.
#              - Not run against a real tenant yet (tests use stand-ins for
#                az/op: tests/entra_lab_setup_test.sh).
#              - Reference: docs/evidence/entra-oauth-2026-12/raw/entra-setup-oneoff.sh
# Usage......: entra_lab_setup.sh [--dry-run] [--delete --yes] [--help]
# Reference..: https://github.com/oehrlis/oradba-labs, docs/entra-oauth.md
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly GRAPH="https://graph.microsoft.com/v1.0"
readonly SCOPE_VALUE="session:scope:connect"
readonly TAGS="EntraID,OraDBA"

DRY_RUN=false
DO_DELETE=false
ASSUME_YES=false
TMP_DIR=""

# ------------------------------------------------------------------------------
# Function...: usage
# Purpose....: Print usage (to stderr on a non-zero exit code) and exit
# ------------------------------------------------------------------------------
usage() {
    local rc="${1:-0}"
    if [[ ${rc} -ne 0 ]]; then
        exec >&2
    fi
    cat << EOF
Usage: ${SCRIPT_NAME} [options]

Create (or with --delete remove) the Entra objects of the lab tenant.

Options:
  -n, --dry-run   Read the tenant, print what would change, change nothing
      --delete    Remove all objects of this script (assignments, users, group,
                  service principals, apps) and their 1Password items; needs --yes
  -y, --yes       Required for --delete (no prompt)
  -h, --help      Show this help

Environment:
  ENTRA_TENANT_ID    Lab tenant (required, must equal the az login tenant)
  ENTRA_DOMAIN       Verified custom domain of the tenant (required)
  OP_VAULT           1Password vault for passwords, secret and IDs (required)
  ENTRA_NAME_PREFIX  Name prefix of apps and group (default: oradba-lab)
  ENTRA_IDS_FILE     Write the lab.env lines there (mode 600); default: stdout
  ENTRA_SECRET_END   End date of the service principal secret (default: +180 days)

Exit codes: 0 done, 1 error, 2 usage
EOF
    exit "${rc}"
}

log_info() { echo "INFO: $*"; }
log_warn() { echo "WARN: $*" >&2; }
die() {
    echo "ERROR: $*" >&2
    exit 1
}

cleanup() {
    [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]] && rm -rf "${TMP_DIR}"
    return 0
}

# ------------------------------------------------------------------------------
# Function...: parse_args
# Purpose....: Parse the command line; an unknown switch is an error
# ------------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -n | --dry-run) DRY_RUN=true ;;
            --delete) DO_DELETE=true ;;
            -y | --yes) ASSUME_YES=true ;;
            -h | --help) usage 0 ;;
            *)
                echo "ERROR: unknown option: $1" >&2
                usage 2
                ;;
        esac
        shift
    done
    if [[ "${DO_DELETE}" == true && "${ASSUME_YES}" != true && "${DRY_RUN}" != true ]]; then
        die "--delete removes objects and 1Password items: add --yes (or --dry-run to preview)"
    fi
    if [[ "${ASSUME_YES}" == true && "${DO_DELETE}" != true ]]; then
        log_warn "--yes has no effect without --delete"
    fi
}

# ------------------------------------------------------------------------------
# Function...: check_env
# Purpose....: Required tools and environment; guard against the wrong tenant
# ------------------------------------------------------------------------------
check_env() {
    local tool current
    for tool in az op jq openssl uuidgen; do
        command -v "${tool}" > /dev/null 2>&1 || die "${tool} not found in PATH"
    done
    TENANT_ID="${ENTRA_TENANT_ID:?set ENTRA_TENANT_ID}"
    DOMAIN="${ENTRA_DOMAIN:?set ENTRA_DOMAIN (verified custom domain)}"
    VAULT="${OP_VAULT:?set OP_VAULT}"
    PREFIX="${ENTRA_NAME_PREFIX:-oradba-lab}"
    [[ "${PREFIX}" =~ ^[a-z0-9-]+$ ]] || die "ENTRA_NAME_PREFIX: lowercase letters, digits and hyphen only"
    current="$(az account show --query tenantId -o tsv)" || die "az is not logged in (az login --tenant ...)"
    [[ "${current}" == "${TENANT_ID}" ]] || die "az is logged in to another tenant than ENTRA_TENANT_ID - aborting (never a corporate tenant)"
    APP_DB="${PREFIX}-db"
    APP_CLIENT="${PREFIX}-client"
    APP_BATCH="${PREFIX}-batch"
    GROUP="grp-${PREFIX}-dba"
    UPN_EXCLUSIVE="luke.skywalker@${DOMAIN}"
    UPN_SHARED="darth.vader@${DOMAIN}"
    IDS_ITEM="Entra OraDBA Lab - IDs"
    BATCH_ITEM="Entra lab - ${APP_BATCH} (service principal)"
    TMP_DIR="$(mktemp -d)"
    chmod 700 "${TMP_DIR}"
    trap cleanup EXIT
}

# ------------------------------------------------------------------------------
# Function...: would / write_step
# Purpose....: Report a planned (dry run) or done step
# ------------------------------------------------------------------------------
would() { log_info "would $*"; }

new_uuid() { uuidgen | tr '[:upper:]' '[:lower:]'; }

# lookups (read only, also used in dry run)
app_id_by_name() { az ad app list --display-name "$1" --query '[0].appId' -o tsv; }
sp_id_by_app() { az ad sp list --filter "appId eq '$1'" --query '[0].id' -o tsv; }
user_id_by_upn() { az ad user list --filter "userPrincipalName eq '$1'" --query '[0].id' -o tsv; }
group_id_by_name() { az ad group list --display-name "$1" --query '[0].id' -o tsv; }
op_item_exists() { op item get "$1" --vault "${VAULT}" > /dev/null 2>&1; }

# ------------------------------------------------------------------------------
# Function...: gen_pwd
# Purpose....: Random initial password (printed to stdout, caller keeps it in a variable)
# ------------------------------------------------------------------------------
gen_pwd() { printf '%sAa1!' "$(openssl rand -base64 18 | tr -d '/+=')"; }

# ------------------------------------------------------------------------------
# Function...: store_login
# Purpose....: 1Password login item; the password goes through the environment
#              of jq and stdin of op, never argv
# ------------------------------------------------------------------------------
store_login() { # title username password
    ENTRA_PW="$3" jq -n --arg t "$1" --arg u "$2" '{
        title: $t, category: "LOGIN",
        urls: [{label: "website", primary: true, href: "https://myapps.microsoft.com"}],
        fields: [
          {id: "username", type: "STRING", purpose: "USERNAME", label: "username", value: $u},
          {id: "password", type: "CONCEALED", purpose: "PASSWORD", label: "password", value: $ENV.ENTRA_PW},
          {id: "notesPlain", type: "STRING", purpose: "NOTES", label: "notesPlain",
           value: "Entra lab tenant, initial password - change at first sign-in"}
        ]}' | op item create --vault "${VAULT}" --tags "${TAGS}" - > /dev/null
}

# ------------------------------------------------------------------------------
# Function...: setup_db_app
# Purpose....: DB app (scope, App Roles, upn claim, Application ID URI) + service principal
# ------------------------------------------------------------------------------
setup_db_app() {
    local body="${TMP_DIR}/db-app.json" obj_id
    DB_APP_ID="$(app_id_by_name "${APP_DB}")"
    if [[ -z "${DB_APP_ID}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            would "create DB app ${APP_DB}, configure scope/App Roles/claim, create its service principal"
            DB_APP_ID="<new-db-app>"
            DB_SP_ID="<new-db-sp>"
            ROLE_SHARED_ID="<new>"
            ROLE_READ_ID="<new>"
            return 0
        fi
        DB_APP_ID="$(az ad app create --display-name "${APP_DB}" --sign-in-audience AzureADMyOrg --query appId -o tsv)"
        log_info "created DB app ${APP_DB}"
    else
        log_info "DB app ${APP_DB} exists"
    fi
    obj_id="$(az ad app show --id "${DB_APP_ID}" --query id -o tsv)"
    SCOPE_ID="$(az ad app show --id "${DB_APP_ID}" --query 'api.oauth2PermissionScopes[0].id' -o tsv)"
    [[ -n "${SCOPE_ID}" ]] || SCOPE_ID="$(new_uuid)"
    ROLE_SHARED_ID="$(az ad app show --id "${DB_APP_ID}" --query "appRoles[?value=='DB_SHARED'].id | [0]" -o tsv)"
    [[ -n "${ROLE_SHARED_ID}" ]] || ROLE_SHARED_ID="$(new_uuid)"
    ROLE_READ_ID="$(az ad app show --id "${DB_APP_ID}" --query "appRoles[?value=='DB_READ'].id | [0]" -o tsv)"
    [[ -n "${ROLE_READ_ID}" ]] || ROLE_READ_ID="$(new_uuid)"

    jq -n --arg uri "https://${DOMAIN}/${DB_APP_ID}" --arg sid "${SCOPE_ID}" --arg scope "${SCOPE_VALUE}" \
        --arg rs "${ROLE_SHARED_ID}" --arg rr "${ROLE_READ_ID}" '{
        identifierUris: [$uri],
        api: {oauth2PermissionScopes: [{
          id: $sid, value: $scope, type: "User", isEnabled: true,
          adminConsentDisplayName: "Connect to Oracle Database",
          adminConsentDescription: "Allows the client to connect to the lab Oracle Database",
          userConsentDisplayName: "Connect to Oracle Database",
          userConsentDescription: "Allows the client to connect to the lab Oracle Database"}]},
        appRoles: [
          {id: $rs, value: "DB_SHARED", displayName: "DB_SHARED", isEnabled: true,
           description: "Shared schema mapping", allowedMemberTypes: ["User", "Application"]},
          {id: $rr, value: "DB_READ", displayName: "DB_READ", isEnabled: true,
           description: "Global role mapping", allowedMemberTypes: ["User", "Application"]}],
        optionalClaims: {accessToken: [{name: "upn", essential: false}]}
      }' > "${body}"
    if [[ "${DRY_RUN}" == true ]]; then
        log_info "DB app ${APP_DB}: configuration (scope, App Roles, claim) is re-applied by PATCH on a real run (same values, idempotent)"
    else
        az rest --method patch --url "${GRAPH}/applications/${obj_id}" \
            --headers Content-Type=application/json --body "@${body}" > /dev/null
    fi
    DB_SP_ID="$(sp_id_by_app "${DB_APP_ID}")"
    if [[ -z "${DB_SP_ID}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            would "create service principal of ${APP_DB}"
            DB_SP_ID="<new-db-sp>"
        else
            DB_SP_ID="$(az ad sp create --id "${DB_APP_ID}" --query id -o tsv)"
            log_info "created service principal of ${APP_DB}"
        fi
    else
        log_info "service principal of ${APP_DB} exists"
    fi
}

# ------------------------------------------------------------------------------
# Function...: setup_client_app
# Purpose....: Public client app, delegated permission on the DB scope, admin consent
# ------------------------------------------------------------------------------
setup_client_app() {
    local cl_sp grant
    CL_APP_ID="$(app_id_by_name "${APP_CLIENT}")"
    if [[ -z "${CL_APP_ID}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            would "create client app ${APP_CLIENT} (public client, redirect http://localhost, device code), its service principal and admin consent"
            CL_APP_ID="<new-client-app>"
            return 0
        fi
        CL_APP_ID="$(az ad app create --display-name "${APP_CLIENT}" --sign-in-audience AzureADMyOrg \
            --public-client-redirect-uris http://localhost --is-fallback-public-client true --query appId -o tsv)"
        log_info "created client app ${APP_CLIENT}"
    else
        log_info "client app ${APP_CLIENT} exists"
    fi
    if [[ "${DRY_RUN}" == true ]]; then
        log_info "client app ${APP_CLIENT}: required resource access re-applied on a real run (idempotent)"
    else
        az ad app update --id "${CL_APP_ID}" \
            --required-resource-accesses "[{\"resourceAppId\":\"${DB_APP_ID}\",\"resourceAccess\":[{\"id\":\"${SCOPE_ID}\",\"type\":\"Scope\"}]}]"
    fi
    cl_sp="$(sp_id_by_app "${CL_APP_ID}")"
    if [[ -z "${cl_sp}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            would "create service principal of ${APP_CLIENT}"
            cl_sp="<new-client-sp>"
        else
            cl_sp="$(az ad sp create --id "${CL_APP_ID}" --query id -o tsv)"
            log_info "created service principal of ${APP_CLIENT}"
        fi
    else
        log_info "service principal of ${APP_CLIENT} exists"
    fi
    grant=""
    if [[ "${cl_sp}" != "<"* && "${DB_SP_ID}" != "<"* ]]; then
        grant="$(az rest --method get \
            --url "${GRAPH}/oauth2PermissionGrants?\$filter=clientId eq '${cl_sp}' and resourceId eq '${DB_SP_ID}'" \
            --query 'value[0].id' -o tsv)"
    fi
    if [[ -n "${grant}" ]]; then
        log_info "admin consent exists"
    elif [[ "${DRY_RUN}" == true ]]; then
        would "grant admin consent ${SCOPE_VALUE} to ${APP_CLIENT} (AllPrincipals)"
    else
        az rest --method post --url "${GRAPH}/oauth2PermissionGrants" --headers Content-Type=application/json \
            --body "{\"clientId\":\"${cl_sp}\",\"consentType\":\"AllPrincipals\",\"resourceId\":\"${DB_SP_ID}\",\"scope\":\"${SCOPE_VALUE}\"}" > /dev/null
        log_info "admin consent granted"
    fi
}

# ------------------------------------------------------------------------------
# Function...: ensure_user
# Purpose....: Create a user if missing (password to 1Password, force change); sets USER_ID
# ------------------------------------------------------------------------------
ensure_user() { # upn display-name
    local upn="$1" name="$2" pwd body
    USER_ID="$(user_id_by_upn "${upn}")"
    if [[ -n "${USER_ID}" ]]; then
        log_info "user ${upn} exists"
        return 0
    fi
    if [[ "${DRY_RUN}" == true ]]; then
        would "create user ${upn} (random password into 1Password vault ${VAULT}, change at first sign-in)"
        USER_ID="<new-user>"
        return 0
    fi
    pwd="$(gen_pwd)"
    body="${TMP_DIR}/user.json"
    : > "${body}"
    chmod 600 "${body}"
    ENTRA_PW="${pwd}" jq -n --arg n "${name}" --arg u "${upn}" --arg m "${upn%%@*}" '{
        accountEnabled: true, displayName: $n, userPrincipalName: $u, mailNickname: ($m | gsub("\\."; "")),
        passwordProfile: {forceChangePasswordNextSignIn: true, password: $ENV.ENTRA_PW}}' > "${body}"
    USER_ID="$(az rest --method post --url "${GRAPH}/users" --headers Content-Type=application/json \
        --body "@${body}" --query id -o tsv)"
    rm -f "${body}"
    store_login "Entra OraDBA Lab - ${upn}" "${upn}" "${pwd}"
    unset pwd
    log_info "created user ${upn} (password in 1Password vault ${VAULT})"
}

# ------------------------------------------------------------------------------
# Function...: assign_role
# Purpose....: App Role assignment on the DB service principal (direct, Entra ID Free)
# ------------------------------------------------------------------------------
assign_role() { # principalId appRoleId label
    local have="0"
    if [[ "$1" != "<"* && "$2" != "<"* && "${DB_SP_ID}" != "<"* ]]; then
        have="$(az rest --method get --url "${GRAPH}/servicePrincipals/${DB_SP_ID}/appRoleAssignedTo" \
            --query "value[?principalId=='$1' && appRoleId=='$2'] | length(@)" -o tsv)"
    fi
    if [[ "${have}" != "0" ]]; then
        log_info "assignment exists: $3"
    elif [[ "${DRY_RUN}" == true ]]; then
        would "assign $3"
    else
        az rest --method post --url "${GRAPH}/servicePrincipals/${DB_SP_ID}/appRoleAssignedTo" \
            --headers Content-Type=application/json \
            --body "{\"principalId\":\"$1\",\"resourceId\":\"${DB_SP_ID}\",\"appRoleId\":\"$2\"}" > /dev/null
        log_info "assigned $3"
    fi
}

# ------------------------------------------------------------------------------
# Function...: setup_users_group
# Purpose....: Users, group and membership, direct role assignments
# ------------------------------------------------------------------------------
setup_users_group() {
    local luke_id vader_id grp_id member
    ensure_user "${UPN_EXCLUSIVE}" "Luke Skywalker"
    luke_id="${USER_ID}"
    ensure_user "${UPN_SHARED}" "Darth Vader"
    vader_id="${USER_ID}"
    assign_role "${vader_id}" "${ROLE_SHARED_ID}" "${UPN_SHARED} -> DB_SHARED"
    assign_role "${vader_id}" "${ROLE_READ_ID}" "${UPN_SHARED} -> DB_READ"

    grp_id="$(group_id_by_name "${GROUP}")"
    if [[ -z "${grp_id}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            would "create group ${GROUP} and add ${UPN_EXCLUSIVE} (App Role assignment of a group needs Entra ID P1: not done here)"
            GRP_ID="<new-group>"
            return 0
        fi
        grp_id="$(az ad group create --display-name "${GROUP}" --mail-nickname "${GROUP}" \
            --description "OraDBA lab - DB access via App Role (needs P1)" --query id -o tsv)"
        log_info "created group ${GROUP}"
    else
        log_info "group ${GROUP} exists"
    fi
    GRP_ID="${grp_id}"
    member="false"
    [[ "${luke_id}" == "<"* ]] || member="$(az ad group member check --group "${grp_id}" --member-id "${luke_id}" --query value -o tsv)"
    if [[ "${member}" == "true" ]]; then
        log_info "${UPN_EXCLUSIVE} is member of ${GROUP}"
    elif [[ "${DRY_RUN}" == true ]]; then
        would "add ${UPN_EXCLUSIVE} to ${GROUP}"
    else
        az ad group member add --group "${grp_id}" --member-id "${luke_id}"
        log_info "added ${UPN_EXCLUSIVE} to ${GROUP}"
    fi
}

# ------------------------------------------------------------------------------
# Function...: setup_batch
# Purpose....: Service principal for client credentials: app, SP, secret (1Password), App Role
# ------------------------------------------------------------------------------
setup_batch() {
    local obj_id secret_file end
    BATCH_APP_ID="$(app_id_by_name "${APP_BATCH}")"
    if [[ -z "${BATCH_APP_ID}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            would "create app ${APP_BATCH}, its service principal, a client secret (1Password ${VAULT}) and assign DB_SHARED"
            return 0
        fi
        BATCH_APP_ID="$(az ad app create --display-name "${APP_BATCH}" --sign-in-audience AzureADMyOrg --query appId -o tsv)"
        log_info "created app ${APP_BATCH}"
    else
        log_info "app ${APP_BATCH} exists"
    fi
    BATCH_SP_ID="$(sp_id_by_app "${BATCH_APP_ID}")"
    if [[ -z "${BATCH_SP_ID}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            would "create service principal of ${APP_BATCH}"
            BATCH_SP_ID="<new-batch-sp>"
        else
            BATCH_SP_ID="$(az ad sp create --id "${BATCH_APP_ID}" --query id -o tsv)"
            log_info "created service principal of ${APP_BATCH}"
        fi
    else
        log_info "service principal of ${APP_BATCH} exists"
    fi
    # the secret is shown once: a new one only when the 1Password item is missing
    if op_item_exists "${BATCH_ITEM}"; then
        log_info "1Password item '${BATCH_ITEM}' exists - no new client secret (rotate by hand: delete the item, rerun)"
    elif [[ "${DRY_RUN}" == true ]]; then
        would "add a client secret to ${APP_BATCH} and store it as 1Password item '${BATCH_ITEM}'"
    else
        end="${ENTRA_SECRET_END:-$(date -u -v+180d +%Y-%m-%dT00:00:00Z 2> /dev/null || date -u -d '+180 days' +%Y-%m-%dT00:00:00Z)}"
        obj_id="$(az ad app show --id "${BATCH_APP_ID}" --query id -o tsv)"
        secret_file="${TMP_DIR}/batch-secret"
        : > "${secret_file}"
        chmod 600 "${secret_file}"
        az rest --method post --url "${GRAPH}/applications/${obj_id}/addPassword" \
            --headers Content-Type=application/json \
            --body "{\"passwordCredential\":{\"displayName\":\"lab-batch\",\"endDateTime\":\"${end}\"}}" \
            --query secretText -o tsv > "${secret_file}"
        [[ -s "${secret_file}" ]] || die "no client secret returned for ${APP_BATCH}"
        jq -n --arg t "${BATCH_ITEM}" --arg u "${BATCH_APP_ID}" --rawfile p "${secret_file}" '{
            title: $t, category: "API_CREDENTIAL", fields: [
              {id: "username", type: "STRING", label: "client_id", value: $u},
              {id: "credential", type: "CONCEALED", label: "client_secret", value: ($p | rtrimstr("\n"))}]}' \
            | op item create --vault "${VAULT}" --tags "${TAGS}" - > /dev/null
        rm -f "${secret_file}"
        log_info "created client secret of ${APP_BATCH} (valid until ${end}, in 1Password vault ${VAULT})"
    fi
    assign_role "${BATCH_SP_ID:-<new>}" "${ROLE_SHARED_ID}" "${APP_BATCH} -> DB_SHARED"
}

# ------------------------------------------------------------------------------
# Function...: print_ids
# Purpose....: lab.env-ready lines (no secrets) and the 1Password IDs item
# ------------------------------------------------------------------------------
print_ids() {
    local out="${ENTRA_IDS_FILE:-}" lines
    lines="$(printf '%s\n' \
        "ENTRA_TENANT_ID=${TENANT_ID}" \
        "ENTRA_DB_APP_ID=${DB_APP_ID}" \
        "ENTRA_DB_APP_ID_URI=https://${DOMAIN}/${DB_APP_ID}" \
        "ENTRA_USER_EXCLUSIVE=${UPN_EXCLUSIVE}" \
        "ENTRA_SCOPE=${SCOPE_VALUE}" \
        "ENTRA_CLIENT_APP_ID=${CL_APP_ID}" \
        "ENTRA_BATCH_APP_ID=${BATCH_APP_ID:-}")"
    if [[ "${DRY_RUN}" == true ]]; then
        log_info "dry run: no lab.env lines written, no 1Password IDs item"
        return 0
    fi
    if [[ -n "${out}" ]]; then
        (umask 077 && printf '%s\n' "${lines}" > "${out}")
        log_info "lab.env lines written to ${out}"
    else
        echo "# lab.env lines (labs/seclab/lab.env):"
        printf '%s\n' "${lines}"
    fi
    if op_item_exists "${IDS_ITEM}"; then
        log_info "1Password item '${IDS_ITEM}' exists - not overwritten (update by hand if IDs changed)"
    else
        jq -n --arg t "${IDS_ITEM}" --arg n "${lines}" \
            --arg role_s "${ROLE_SHARED_ID}" --arg role_r "${ROLE_READ_ID}" --arg grp "${GRP_ID:-}" \
            '{title: $t, category: "SECURE_NOTE", fields: [
              {id: "notesPlain", type: "STRING", purpose: "NOTES", label: "notesPlain",
               value: ($n + "\nROLE_DB_SHARED=" + $role_s + "\nROLE_DB_READ=" + $role_r + "\nGROUP_DBA_ID=" + $grp)}]}' \
            | op item create --vault "${VAULT}" --tags "${TAGS}" - > /dev/null
        log_info "created 1Password item '${IDS_ITEM}'"
    fi
}

# ------------------------------------------------------------------------------
# Function...: delete_all
# Purpose....: Remove everything in reverse order: assignments, users, group,
#              service principals, apps, 1Password items
# ------------------------------------------------------------------------------
del_step() { # label command...
    local label="$1"
    shift
    if [[ "${DRY_RUN}" == true ]]; then
        would "delete ${label}"
    else
        "$@" > /dev/null
        log_info "deleted ${label}"
    fi
}

delete_all() {
    local found=0 app sp id upn db_app db_sp item
    db_app="$(app_id_by_name "${APP_DB}")"
    if [[ -n "${db_app}" ]]; then
        db_sp="$(sp_id_by_app "${db_app}")"
        if [[ -n "${db_sp}" ]]; then
            while IFS= read -r id; do
                [[ -n "${id}" ]] || continue
                found=1
                del_step "App Role assignment ${id}" az rest --method delete \
                    --url "${GRAPH}/servicePrincipals/${db_sp}/appRoleAssignedTo/${id}"
            done < <(az rest --method get --url "${GRAPH}/servicePrincipals/${db_sp}/appRoleAssignedTo" \
                --query 'value[].id' -o tsv)
        fi
    fi
    for upn in "${UPN_EXCLUSIVE}" "${UPN_SHARED}"; do
        id="$(user_id_by_upn "${upn}")"
        if [[ -n "${id}" ]]; then
            found=1
            del_step "user ${upn}" az ad user delete --id "${id}"
        else
            log_info "user ${upn}: not there, skipped"
        fi
    done
    id="$(group_id_by_name "${GROUP}")"
    if [[ -n "${id}" ]]; then
        found=1
        del_step "group ${GROUP}" az ad group delete --group "${id}"
    else
        log_info "group ${GROUP}: not there, skipped"
    fi
    for app in "${APP_BATCH}" "${APP_CLIENT}" "${APP_DB}"; do
        id="$(app_id_by_name "${app}")"
        if [[ -z "${id}" ]]; then
            log_info "app ${app}: not there, skipped"
            continue
        fi
        found=1
        sp="$(sp_id_by_app "${id}")"
        [[ -z "${sp}" ]] || del_step "service principal of ${app}" az ad sp delete --id "${sp}"
        del_step "app ${app}" az ad app delete --id "${id}"
    done
    for item in "Entra OraDBA Lab - ${UPN_EXCLUSIVE}" "Entra OraDBA Lab - ${UPN_SHARED}" "${BATCH_ITEM}" "${IDS_ITEM}"; do
        if op_item_exists "${item}"; then
            found=1
            del_step "1Password item '${item}'" op item delete "${item}" --vault "${VAULT}"
        else
            log_info "1Password item '${item}': not there, skipped"
        fi
    done
    [[ "${found}" -eq 1 ]] || log_info "nothing to delete"
}

# ------------------------------------------------------------------------------
# Function...: main
# ------------------------------------------------------------------------------
main() {
    parse_args "$@"
    check_env
    [[ "${DRY_RUN}" != true ]] || log_info "dry run: lookups only, nothing is changed"
    if [[ "${DO_DELETE}" == true ]]; then
        delete_all
        return 0
    fi
    setup_db_app
    setup_client_app
    setup_users_group
    setup_batch
    print_ids
}

main "$@"
