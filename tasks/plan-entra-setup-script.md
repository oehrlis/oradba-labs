# Plan: Entra lab setup as an idempotent script

Brief for the session that builds it - read this first, nothing has to be reconstructed. Owner: oradba-labs.
Backlog entry: `tasks/open-work.md`, section "Entra ID OAuth". Status 2026-12-01: not started, P3, due 2027-01-15.

## Why

The Entra side of the seclab Entra test (app registrations, App Roles, users, service principal) was set up once by
hand on 2026-11-30/12-01. If the lab tenant is lost, a new tenant is needed (customer PoC, talk demo) or a second
lab runs in parallel, the setup must be repeatable in minutes, not rebuilt from the chat history.

## What exists

- **Reference script:** `docs/evidence/entra-oauth-2026-12/raw/entra-setup-oneoff.sh` - exactly the steps that
  ran, sanitized (tenant, domain, vault from the environment). Idempotent for create, no dry run, no delete
- **What it creates and why:** `docs/entra-oauth.md` sections "App registrations", "Mapping", "Test tenant", "Lab
  result"; measured behaviour in `docs/evidence/entra-oauth-2026-12/README.md`
- **DB side (already scripted):** `common/scripts/configure_entra_id.sh` / `.sql` / `remove_entra_id.sql`, TCPS
  `common/scripts/enable_tcps.sh`, values via `labs/seclab/lab.env` (`ENTRA_*`)
- **Lab tenant facts** (not in the repo): 1Password vault `secrets`, tag `EntraID` - item "Entra OraDBA Lab - IDs"
  (tenant, app and role IDs), user passwords, service principal secret (expires 2027-03-01)

## Objects

<!-- markdownlint-disable MD013 MD060 -->
| Object | Name in the lab | Details |
| --- | --- | --- |
| DB app | `oradba-lab-db` | Application ID URI `https://<domain>/<appId>`, scope `session:scope:connect`, App Roles `DB_SHARED`, `DB_READ` (User + Application), optional claim `upn`, v1 tokens; service principal |
| Client app | `oradba-lab-client` | public client, redirect `http://localhost`, fallback public client (device code), delegated permission on the DB scope, admin consent (`oauth2PermissionGrants`, AllPrincipals) |
| Service principal | `oradba-lab-batch` | client secret (1Password, `API_CREDENTIAL`), App Role `DB_SHARED` |
| Users | `luke.skywalker@<domain>` (exclusive), `darth.vader@<domain>` (shared: `DB_SHARED` + `DB_READ`) | password generated, sent via stdin/file only, force change at first sign-in, stored in 1Password |
| Group | `grp-oradba-lab-dba` | member luke; App Role assignment only with Entra ID P1 |
<!-- markdownlint-restore -->

## Target

- Script `scripts/entra_lab_setup.sh` (runs on the Mac with `az`, `op`, `jq`, not in a container); OraDBA header
  (`/bash-header`), `set -euo pipefail`, shellcheck clean
- Flags: `--dry-run` (print planned Graph/az calls, change nothing), `--delete` (remove everything it created,
  App Role assignments first, then users, group, service principals, apps; 1Password items only with `--yes`),
  `--yes` (no prompt), `--help`; environment `ENTRA_TENANT_ID`, `ENTRA_DOMAIN`, `OP_VAULT`, optional name prefix
- Idempotent: every object looked up by display name / UPN first; existing objects reported, not duplicated
- Secrets never in argv: Graph bodies with passwords via 600 temp files, 1Password via `op item create -` on stdin
- Output: `lab.env`-ready lines (`ENTRA_TENANT_ID`, `ENTRA_DB_APP_ID`, `ENTRA_DB_APP_ID_URI`,
  `ENTRA_USER_EXCLUSIVE`) plus the 1Password IDs item - no IDs written into the repo
- Guard: abort if `az account show` is not the expected tenant (never a corporate tenant)
- Every skip prints what was skipped and the command that does it (no silent `continue`)

## Acceptance

1. `--dry-run` against the existing lab tenant lists only "exists" lines
2. In a second, empty test tenant: run, then the seclab login with SQLcl works for both users (exclusive + shared),
   service principal token login works (`TOKEN_AUTH=OAUTH`)
3. `--delete --yes` leaves the test tenant without lab objects; a second `--delete` reports "nothing to delete"
4. `make check` green; CHANGELOG entry; evidence README links the script instead of the one-off reference

## Open decisions (ask before building)

- Location `scripts/` (new folder) vs `common/scripts/` (today: scripts that run inside the containers)
- Optional P1 objects (group assignment, Conditional Access policy) in the script or separate
