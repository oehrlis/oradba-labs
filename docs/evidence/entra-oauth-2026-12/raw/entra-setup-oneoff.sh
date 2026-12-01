#!/usr/bin/env bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: entra-setup-oneoff.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.01
# Revision...: v0.1.0 (reference, not maintained tooling)
# Purpose....: The one-off Entra lab setup that ran on 2026-11-30, kept as the
#              template for the idempotent setup script
#              (tasks/plan-entra-setup-script.md). Sanitized: tenant, domain and
#              vault come from the environment, no IDs in the file.
# Notes......: - Needs az CLI logged in as the lab tenant admin, op CLI, jq.
#              - Test users and demo names as used in the lab (Star Wars); the
#                service principal step ran separately on 2026-12-01 and is
#                appended at the end.
#              - No --dry-run / --delete / --yes: that is what the real script adds.
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

TENANT_ID="${ENTRA_TENANT_ID:?set ENTRA_TENANT_ID}"
DOMAIN="${ENTRA_DOMAIN:?set ENTRA_DOMAIN (verified custom domain)}"
VAULT="${OP_VAULT:?set OP_VAULT}"
TAGS="EntraID,OraDBA"
OUT="${ENTRA_IDS_FILE:-./ids.env}"
GRAPH="https://graph.microsoft.com/v1.0"

[[ "$(az account show --query tenantId -o tsv)" == "$TENANT_ID" ]] || { echo "ERROR: wrong tenant" >&2; exit 1; }

gen_pwd() { printf '%sAa1!' "$(openssl rand -base64 18 | tr -d '/+=')"; }

store_login() { # title username password
  jq -n --arg t "$1" --arg u "$2" --arg p "$3" '{
    title: $t, category: "LOGIN",
    urls: [{label: "website", primary: true, href: "https://myapps.microsoft.com"}],
    fields: [
      {id: "username", type: "STRING", purpose: "USERNAME", label: "username", value: $u},
      {id: "password", type: "CONCEALED", purpose: "PASSWORD", label: "password", value: $p},
      {id: "notesPlain", type: "STRING", purpose: "NOTES", label: "notesPlain",
       value: "Entra lab tenant OraDBA Lab, initial password - change at first sign-in"}
    ]}' | op item create --vault "$VAULT" --tags "$TAGS" - >/dev/null
}

# --- DB app -------------------------------------------------------------------
DB_APP_ID=$(az ad app list --display-name oradba-lab-db --query '[0].appId' -o tsv)
if [[ -z "$DB_APP_ID" ]]; then
  DB_APP_ID=$(az ad app create --display-name oradba-lab-db --sign-in-audience AzureADMyOrg --query appId -o tsv)
  echo "created DB app $DB_APP_ID"
else
  echo "DB app exists $DB_APP_ID"
fi
DB_OBJ_ID=$(az ad app show --id "$DB_APP_ID" --query id -o tsv)
SCOPE_ID=$(az ad app show --id "$DB_APP_ID" --query 'api.oauth2PermissionScopes[0].id' -o tsv)
[[ -n "$SCOPE_ID" ]] || SCOPE_ID=$(uuidgen | tr '[:upper:]' '[:lower:]')
ROLE_SHARED_ID=$(az ad app show --id "$DB_APP_ID" --query "appRoles[?value=='DB_SHARED'].id | [0]" -o tsv)
[[ -n "$ROLE_SHARED_ID" ]] || ROLE_SHARED_ID=$(uuidgen | tr '[:upper:]' '[:lower:]')
ROLE_READ_ID=$(az ad app show --id "$DB_APP_ID" --query "appRoles[?value=='DB_READ'].id | [0]" -o tsv)
[[ -n "$ROLE_READ_ID" ]] || ROLE_READ_ID=$(uuidgen | tr '[:upper:]' '[:lower:]')

jq -n --arg uri "https://$DOMAIN/$DB_APP_ID" --arg sid "$SCOPE_ID" \
  --arg rs "$ROLE_SHARED_ID" --arg rr "$ROLE_READ_ID" '{
  identifierUris: [$uri],
  api: {oauth2PermissionScopes: [{
    id: $sid, value: "session:scope:connect", type: "User", isEnabled: true,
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
}' > "${TMPDIR:-/tmp}/db-app.json"
az rest --method patch --url "$GRAPH/applications/$DB_OBJ_ID" \
  --headers Content-Type=application/json --body "@${TMPDIR:-/tmp}/db-app.json"
DB_SP_ID=$(az ad sp list --filter "appId eq '$DB_APP_ID'" --query '[0].id' -o tsv)
[[ -n "$DB_SP_ID" ]] || DB_SP_ID=$(az ad sp create --id "$DB_APP_ID" --query id -o tsv)
echo "DB app configured, SP $DB_SP_ID"

# --- Client app ---------------------------------------------------------------
CL_APP_ID=$(az ad app list --display-name oradba-lab-client --query '[0].appId' -o tsv)
if [[ -z "$CL_APP_ID" ]]; then
  CL_APP_ID=$(az ad app create --display-name oradba-lab-client --sign-in-audience AzureADMyOrg \
    --public-client-redirect-uris http://localhost --is-fallback-public-client true --query appId -o tsv)
  echo "created client app $CL_APP_ID"
else
  echo "client app exists $CL_APP_ID"
fi
az ad app update --id "$CL_APP_ID" \
  --required-resource-accesses "[{\"resourceAppId\":\"$DB_APP_ID\",\"resourceAccess\":[{\"id\":\"$SCOPE_ID\",\"type\":\"Scope\"}]}]"
CL_SP_ID=$(az ad sp list --filter "appId eq '$CL_APP_ID'" --query '[0].id' -o tsv)
[[ -n "$CL_SP_ID" ]] || CL_SP_ID=$(az ad sp create --id "$CL_APP_ID" --query id -o tsv)
GRANT=$(az rest --method get --url "$GRAPH/oauth2PermissionGrants?\$filter=clientId eq '$CL_SP_ID' and resourceId eq '$DB_SP_ID'" --query 'value[0].id' -o tsv)
if [[ -z "$GRANT" ]]; then
  az rest --method post --url "$GRAPH/oauth2PermissionGrants" --headers Content-Type=application/json \
    --body "{\"clientId\":\"$CL_SP_ID\",\"consentType\":\"AllPrincipals\",\"resourceId\":\"$DB_SP_ID\",\"scope\":\"session:scope:connect\"}" >/dev/null
  echo "admin consent granted"
else
  echo "admin consent exists"
fi

# --- Users --------------------------------------------------------------------
declare -A USER_IDS
for spec in "luke.skywalker:Luke Skywalker" "darth.vader:Darth Vader"; do
  upn="${spec%%:*}@$DOMAIN"; name="${spec#*:}"
  uid=$(az ad user list --filter "userPrincipalName eq '$upn'" --query '[0].id' -o tsv)
  if [[ -z "$uid" ]]; then
    pwd=$(gen_pwd)
    body=$(mktemp); chmod 600 "$body"
    jq -n --arg n "$name" --arg u "$upn" --arg m "${upn%%@*}" --arg p "$pwd" '{
      accountEnabled: true, displayName: $n, userPrincipalName: $u, mailNickname: ($m | gsub("\\."; "")),
      passwordProfile: {forceChangePasswordNextSignIn: true, password: $p}}' > "$body"
    uid=$(az rest --method post --url "$GRAPH/users" --headers Content-Type=application/json \
      --body "@$body" --query id -o tsv)
    rm -f "$body"
    store_login "Entra OraDBA Lab - $upn" "$upn" "$pwd"
    unset pwd
    echo "created user $upn (password in 1Password $VAULT)"
  else
    echo "user exists $upn"
  fi
  USER_IDS[$upn]="$uid"
done

# --- App role assignments (direct, Entra ID Free) ------------------------------
assign() { # principalId appRoleId label
  local have
  have=$(az rest --method get --url "$GRAPH/servicePrincipals/$DB_SP_ID/appRoleAssignedTo" \
    --query "value[?principalId=='$1' && appRoleId=='$2'] | length(@)" -o tsv)
  if [[ "$have" == "0" ]]; then
    az rest --method post --url "$GRAPH/servicePrincipals/$DB_SP_ID/appRoleAssignedTo" \
      --headers Content-Type=application/json \
      --body "{\"principalId\":\"$1\",\"resourceId\":\"$DB_SP_ID\",\"appRoleId\":\"$2\"}" >/dev/null
    echo "assigned $3"
  else
    echo "assignment exists $3"
  fi
}
assign "${USER_IDS[darth.vader@$DOMAIN]}" "$ROLE_SHARED_ID" "darth.vader -> DB_SHARED"
assign "${USER_IDS[darth.vader@$DOMAIN]}" "$ROLE_READ_ID" "darth.vader -> DB_READ"

# --- Group (assignment to App Role needs P1 - later) ---------------------------
GRP_ID=$(az ad group list --display-name grp-oradba-lab-dba --query '[0].id' -o tsv)
[[ -n "$GRP_ID" ]] || GRP_ID=$(az ad group create --display-name grp-oradba-lab-dba \
  --mail-nickname grp-oradba-lab-dba --description "OraDBA lab - DB access via App Role (needs P1)" --query id -o tsv)
for upn in luke.skywalker@$DOMAIN; do
  if [[ "$(az ad group member check --group "$GRP_ID" --member-id "${USER_IDS[$upn]}" --query value -o tsv)" != "true" ]]; then
    az ad group member add --group "$GRP_ID" --member-id "${USER_IDS[$upn]}"
    echo "added $upn to grp-oradba-lab-dba"
  fi
done

cat > "$OUT" <<EOF
TENANT_ID=$TENANT_ID
DB_APP_ID=$DB_APP_ID
DB_APP_ID_URI=https://$DOMAIN/$DB_APP_ID
DB_SP_ID=$DB_SP_ID
SCOPE=session:scope:connect
CLIENT_APP_ID=$CL_APP_ID
ROLE_DB_SHARED=$ROLE_SHARED_ID
ROLE_DB_READ=$ROLE_READ_ID
GROUP_DBA_ID=$GRP_ID
EOF
echo "ids written to $OUT"

# --- Service principal (ran separately 2026-12-01) ------------------------------
BA=$(az ad app list --display-name oradba-lab-batch --query '[0].appId' -o tsv)
[[ -n "$BA" ]] || BA=$(az ad app create --display-name oradba-lab-batch --sign-in-audience AzureADMyOrg --query appId -o tsv)
BSP=$(az ad sp list --filter "appId eq '$BA'" --query '[0].id' -o tsv)
[[ -n "$BSP" ]] || BSP=$(az ad sp create --id "$BA" --query id -o tsv)
secret_file=$(mktemp); chmod 600 "$secret_file"
az rest --method post --url "$GRAPH/applications/$(az ad app show --id "$BA" --query id -o tsv)/addPassword" \
  --headers Content-Type=application/json \
  --body '{"passwordCredential":{"displayName":"lab-batch","endDateTime":"2027-03-01T00:00:00Z"}}' \
  --query secretText -o tsv > "$secret_file"
jq -n --arg u "$BA" --rawfile p "$secret_file" '{title: "Entra lab - oradba-lab-batch (service principal)",
  category: "API_CREDENTIAL", fields: [
    {id: "username", type: "STRING", label: "client_id", value: $u},
    {id: "credential", type: "CONCEALED", label: "client_secret", value: ($p | rtrimstr("\n"))}]}' \
  | op item create --vault "$VAULT" --tags "$TAGS" - >/dev/null
rm -f "$secret_file"
assign "$BSP" "$ROLE_SHARED_ID" "oradba-lab-batch -> DB_SHARED"
printf 'BATCH_APP_ID=%s\nBATCH_SP_ID=%s\n' "$BA" "$BSP" >> "$OUT"
# token for the service principal (client credentials, secret from a file, never argv):
#   curl -s -X POST "https://login.microsoftonline.com/$TENANT_ID/oauth2/v2.0/token" \
#     --data-urlencode "client_id=$BA" --data-urlencode "client_secret@<file>" \
#     --data-urlencode "scope=https://$DOMAIN/$DB_APP_ID/.default" --data-urlencode "grant_type=client_credentials"
# - EOF ------------------------------------------------------------------------
