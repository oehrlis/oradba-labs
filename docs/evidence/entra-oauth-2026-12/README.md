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
- Token file for clients without a browser: [raw/entra-pkce-token.py](raw/entra-pkce-token.py)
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
| 16 | macOS thick client | **SQL*Plus works** - SQL*Plus 23.26.2 from Instant Client for macOS (arm64) fetches the token itself via browser (`AZURE_INTERACTIVE`); the documentation names Windows/Linux only. The SQLcl `jdbc:oracle:oci8` login is no proof for OCI: SQLcl had the Java provider (`jdbc-azure`) installed. `MFA_METHODS` stays empty | `TNS_ADMIN=... sqlplus /@alias`, 2026-12-01 |
| 17 | Token expiry in an open session | **session survives** - token valid until 09:51:59 UTC, session alive until 10:41:59 UTC and a new query after 50 min past expiry succeeded; the token is checked at logon only. Disabling in Entra: see row 18 | service-principal session, heartbeat every 5 min, final `SELECT` after the loop - [raw/token-expiry-heartbeat.txt](raw/token-expiry-heartbeat.txt) |
| 18 | Leaver: principal disabled in Entra | Entra issues **no new token** (AADSTS7000112), but a **new DB logon with the already issued token still works** until it expires, and the **open session keeps working**. Leaver window = remaining token lifetime for new logons, unlimited for open sessions. Tested with the service principal; for users **Assumption** (same validation, token signature and expiry only) | `accountEnabled=false` on the service principal with one session held, new token request, new logon with the old token file, re-enabled afterwards |
| 19 | Parameters only in CDB$ROOT | **not inherited** - after `RESET` in the PDB, `IDENTITY_PROVIDER_TYPE` shows `NONE` there and the token logon fails; set both parameters per PDB. PDB restart not tested | `ALTER SYSTEM SET` in root, `RESET` in `LABPDB1`, logon, restored |
| 20 | ID token instead of access token | **rejected**, ORA-01017 (ID token: v2, `aud` = client app); not in the Unified Audit (fails before mapping). The access token from the same device-code login works | device-code flow with `openid profile <app-id-uri>/session:scope:connect`, both tokens as token file |
| 21 | Data Pump with token | **works** - `expdp "/@alias"` and `impdp ... sqlfile=` with `TOKEN_AUTH=OAUTH` token file, jobs run as the shared schema; needs the usual privileges (`CREATE TABLE`, quota, directory) | service-principal token, test schema exported, objects removed - [raw/data-pump-token.txt](raw/data-pump-token.txt) |
| 22 | SQL Developer Desktop 26.2 (macOS), thick driver | **works** - browser login, `TOKEN_GLOBAL`, `GLOBAL EXCLUSIVE`, TCPS; DB side `v$session_connect_info.client_driver = jdbcoci : 23.26.2.0.0` for all four LUKE sessions. Prerequisites on macOS: (1) the bundled JDK's `jdk/lib/jspawnhelper` must be executable - the download lost the x bit and macOS App Management blocks `chmod` in `/Applications`, so the client test failed with `posix_spawn failed` (fix: copy the app to `~/Applications`); (2) `AddVMOption -Djava.library.path=<instant client>` in `product.conf`, because SIP strips `DYLD_LIBRARY_PATH` from the launcher script - without it the OCI load fails and SQL Developer silently falls back to thin (ORA-18726, Azure provider missing); (3) `TNS_ADMIN` for the native client (`open --env TNS_ADMIN=...`). JDBC thin with provider JARs via `product.conf`: ORA-18726 (not visible to the driver's class loader) | 2026-12-01, Instant Client 23.26.2, "Use Oracle Client" on, TNS alias with `TOKEN_AUTH=AZURE_INTERACTIVE`; client test "native OCI library load ... OK" |
| 23 | Toad for Oracle 2026 R2 (26.2) on macOS | **works with a token file only.** Toad on macOS is the Windows program under Wine (CrossOver) with its own Windows Instant Client 23.7 and 19.26 - the macOS Instant Client is not used. `AZURE_INTERACTIVE` fails with ORA-25722 (no browser from Wine). With `TOKEN_AUTH=OAUTH` + `TOKEN_LOCATION` (Windows path `Z:\...`) and client 23.7: logon as LUKE, `v$session_connect_info.client_driver = OCI 23.7.0.25.1`, authentication `GLOBAL`, Unified Audit LOGON with the Entra object ID. Token fetched outside Toad by a browser login | 2026-12-01; TNS files in `~/Library/Application Support/Quest Software/TnsAdmin/` (Toad's default when `TNS_ADMIN` is unset), wallet as `Z:\` path; token: [raw/entra-pkce-token.py](raw/entra-pkce-token.py) |
| 24 | Device-code flow under Security Defaults | **blocked** on the second run of the day: AADSTS530035 ("blocked by security defaults") after a successful sign-in, for the public client app; the same flow had worked in the morning (row 20). Without P1 there is no per-app exception. Browser login (auth code + PKCE, `http://localhost`) works. Consequence: do not rely on `AZURE_DEVICE_CODE` - Security Defaults or Conditional Access can block it | 2026-12-01 14:43, free tenant with Security Defaults; error page "You don't have access to this", code 530035 |
| 25 | SQL Developer for VS Code 26.3.1 (macOS) | **works** - JDBC thin, browser login; DB side `client_driver = jdbcthin : 23.26.2.0.0`, `GLOBAL`, two Unified Audit LOGONs with the Entra object ID. The connection dialog has **no Entra option** (Authentication Type: Default or Kerberos only): use Connection Type **TNS** with an alias carrying `TOKEN_AUTH=AZURE_INTERACTIVE` in its `SECURITY` section, username and password empty. Needs `ojdbc-provider-azure`: `sdk install jdbc-azure` with the extension's own SQLcl (lands in the extension's `dbtools/lib/sdks/jdbc-azure/`, so repeat after an extension update), then reload the window | 2026-12-01, extension `oracle.sql-developer` 26.3.1, alias `SECLAB_ENTRA` |
| 26 | Leaver: **user** disabled in Entra | same as the service principal (row 18): after `accountEnabled=false` an open session kept working (query 2 min later) and a **new** logon with the already issued token succeeded; re-enabled afterwards. Closes the user part of row 18 | 2026-12-01 15:00-15:04, LUKE, SQL*Plus 23.26 on macOS with `TOKEN_AUTH=OAUTH` token file |
| 27 | Entra unreachable from the database (key cache) | **keys are cached in the PDB**: with the Entra endpoints blocked in the container (`/etc/hosts`), a new token logon still worked. After `ALTER PLUGGABLE DATABASE ... CLOSE/OPEN` during the outage the cache was gone: ORA-01017, alert log "REST API call failed to get public key from endpoint", URL `https://login.windows.net/common/discovery/keys`. So: an outage alone does not stop logons with valid tokens, an outage **plus PDB/instance restart** does. Cache lifetime without restart not measured. Firewall: the database needs `login.windows.net` (keys), not only `login.microsoftonline.com` | 2026-12-01 15:04-15:10, seclab db26, hosts file restored, logon verified afterwards |
| 28 | 19c (19.27, seclab db19) | **works** - SQL*Plus 19c with `TOKEN_AUTH=OAUTH` token file over TCPS: `TOKEN_GLOBAL`, `AUTHENTICATED_IDENTITY` = UPN, exclusive mapping `AZURE_USER=`; same parameters as 26ai (`IDENTITY_PROVIDER_TYPE`, `IDENTITY_PROVIDER_CONFIG` in the PDB). Over plain TCP the 19c client refuses: ORA-25700 (no TLS). Audit values on 19c not measured | 2026-12-01, temporary TCPS listener in the container (static service, self-signed wallet under `/tmp`), removed afterwards |
<!-- markdownlint-restore -->

## Not measured

- Group assignment to App Roles and Conditional Access (need Entra ID P1)
- 19c (seclab db19)
- Windows tools (Toad under Windows, DBeaver, MSTR, ODBC) - Toad uses OCI (rows 16, 23), with a 23.4+ client
  `AZURE_INTERACTIVE` should work natively on Windows; on macOS only the token file works (row 23)
- How long the database caches the Entra signing keys without a restart (row 27: survives an outage, not a
  PDB restart)
- 19c audit values (`EXTERNAL_USERID`) and a permanent TCPS setup for the db19 image
- Coexistence of CMU and Entra in one PDB
