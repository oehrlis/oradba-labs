# Microsoft Entra ID token logon - lab evidence (2026-11-30 / 2026-12-01)

Measurements behind [../../entra-oauth.md](../../entra-oauth.md). Every row is a test that ran on the lab below;
anything not in this table is research or assumption and is marked as such in the main document.

- **Database:** `seclab` db26, Oracle AI Database 26ai Free 23.26.3, PDB `LABPDB1`, TCPS 2484 (host 1578)
- **Identity:** own Entra lab tenant (Entra ID Free), custom domain verified, v1 access tokens
- **Objects:** DB app with App Roles `DB_SHARED` / `DB_READ`, public client app, two users (exclusive and shared),
  one service principal (client credentials, App Role `DB_SHARED`)
- **DB mapping:** `LUKE` (`AZURE_USER=<upn>`), `EMPIRE` (`AZURE_ROLE=DB_SHARED`), role `EMPIRE_READ`
  (`AZURE_ROLE=DB_READ`), LOGON policy `ORADBA_ENTRA_LOGON`
- **Clients:** SQLcl 26.3 with `jdbc-azure` 1.1.0 on macOS (`AZURE_INTERACTIVE`), SQL*Plus 23.26 in the container
  (`AZURE_DEVICE_CODE`, `OAUTH` token file)
- IDs (tenant, apps, object IDs) are deliberately replaced by placeholders
- Entra setup as it ran: [raw/entra-setup-oneoff.sh](raw/entra-setup-oneoff.sh) (sanitized reference; the
  idempotent script is planned in `tasks/plan-entra-setup-script.md`)

## Results

<!-- markdownlint-disable MD013 MD060 -->
| # | Test | Result | How |
| --- | --- | --- | --- |
| 1 | TCPS via image `configTcps.sh` | works; script rebuilds wallet and certificate on every call | `enable_tcps.sh` calls it only while `.tls-wallet/cwallet.sso` is missing; after a container recreate the host sees the same SHA256 fingerprint as the client wallet |
| 2 | Client wallet `sqlnet.ora` | `DIRECTORY = ./` - ORA-28759 unless run from the wallet directory | `sqlplus` from another directory vs. `cd` into it |
| 3 | Outbound key endpoint | HTTP 200 from the container, no proxy, no DB wallet | `curl https://login.windows.net/common/discovery/keys` |
| 4 | Browser login, exclusive mapping | `SESSION_USER=LUKE`, `AUTHENTICATION_METHOD=TOKEN_GLOBAL`, `IDENTIFICATION_TYPE=GLOBAL EXCLUSIVE`, `NETWORK_PROTOCOL=tcps` | SQLcl `connect /@alias`, `TOKEN_AUTH=AZURE_INTERACTIVE` |
| 5 | Browser login, shared mapping + global role | `SESSION_USER=EMPIRE`, `GLOBAL SHARED`, session roles `EMPIRE_READ` (+ granted roles) | same, other user |
| 6 | Session context identity (person) | `AUTHENTICATED_IDENTITY` = UPN, `ENTERPRISE_IDENTITY` = Entra object ID | `SYS_CONTEXT('USERENV', ...)` |
| 7 | Unified Audit identity (person) | `EXTERNAL_USERID` = Entra object ID, `GLOBAL_USERID` empty, `AUTHENTICATION_TYPE` `(TYPE=(NETWORK SERVICE));(CLIENT ADDRESS=((PROTOCOL=tcps)...` | `UNIFIED_AUDIT_TRAIL`, LOGON policy |
| 8 | `APPLICATION_ID` column | missing in 23.26.3 (ORA-00904), listed in the 26ai Reference | query on `UNIFIED_AUDIT_TRAIL` |
| 9 | Service principal logon | `SESSION_USER=EMPIRE`, identity values = **application (client) ID**, not the service principal object ID; no global role | client-credentials token (`scope=<app-id-uri>/.default`, `roles: [DB_SHARED]`), `TOKEN_AUTH=OAUTH` + `TOKEN_LOCATION` |
| 10 | `SESSIONS_PER_USER 1` on the shared schema | second service-principal logon **and** a browser logon of a different user fail with ORA-02391; the failed logon is audited with the person's object ID, `RETURN_CODE 2391` | profile on `EMPIRE`, one held session |
| 11 | Proxy authentication | works; `SESSION_USER`=target, `PROXY_USER`=`EMPIRE`, `AUTHENTICATION_METHOD=TOKEN_GLOBAL_PROXY` | `ALTER USER <target> GRANT CONNECT THROUGH empire`, `connect [<target>]/@alias` |
| 12 | Connected-user DB link db26 -> db19 | fails, ORA-01017 + ORA-02063 - the token is not passed on | public link without `CONNECT TO`, query from a token session |
| 13 | Scheduler jobs owned by global users | `SUCCEEDED` for the shared and the exclusive user (PL/SQL job, background run) | `DBMS_SCHEDULER.RUN_JOB(..., use_current_session => FALSE)` |
| 14 | `NOAUDIT` of a `BY user` policy | needs the same `BY` clause, ORA-46361 otherwise | `configure_entra_id.sql` rerun |
| 15 | `UNIFIED_AUDIT_TRAIL` access | only `AUDIT_ADMIN` / `AUDIT_VIEWER`; `SELECT_CATALOG_ROLE` is not enough | `DBA_TAB_PRIVS` |
| 16 | macOS thick client | **works** - SQL*Plus 23.26.2 from Instant Client for macOS (arm64) fetches the token itself via browser (`AZURE_INTERACTIVE`), SQLcl via `jdbc:oracle:oci8` as well; the documentation names Windows/Linux only. `MFA_METHODS` stays empty - the DB does not see Entra MFA | `TNS_ADMIN=... sqlplus /@alias`, 2026-12-01 |
| 17 | Token expiry in an open session | **session survives** - token valid until 09:51:59 UTC, session alive until 10:41:59 UTC and a new query after 50 min past expiry succeeded; the token is checked at logon only. **Not tested:** disabling the user in Entra - that open sessions survive it is an inference from this result | service-principal session, heartbeat every 5 min, final `SELECT` after the loop - [raw/token-expiry-heartbeat.txt](raw/token-expiry-heartbeat.txt) |
<!-- markdownlint-restore -->

## Not measured

- Group assignment to App Roles and Conditional Access (need Entra ID P1)
- 19c (seclab db19)
- Windows tools (Toad, DBeaver, MSTR, ODBC)
- How long the database caches the Entra signing keys
- Coexistence of CMU and Entra in one PDB
