# Oracle Database Authentication with Microsoft Entra ID (OAuth2)

Feasibility, effort and limits of logging on to Oracle Database 19c and 26ai with a Microsoft Entra ID
(formerly Azure AD) OAuth2 access token, plus the lab test on `seclab` db26. Research status 2026-11-30, lab results
2026-11-30/12-01 - measurements in [evidence/entra-oauth-2026-12](evidence/entra-oauth-2026-12/README.md). Moved
from oci-labs on 2026-12-01. Every statement carries a source; anything not documented is marked **Assumption**.

Abbreviations for the sources used most often:

- **S19** - [19c Security Guide, Entra ID chapter][s19-intro]
- **S26** - [26ai Security Guide, Entra ID chapter][s26-intro]
- **DR26** - [26ai: enabling clients to retrieve Entra ID tokens directly][dr26]

---

## Summary

- **Feasible on 19c and 26ai.** Server floor: 19.18 per the Security Guide (the Reference says 19.16), no
  21c. The database only validates the token. MFA and Conditional Access apply at Entra when the token is
  issued.
- **Interactive SSO (browser login) depends on the client, not on the database.** Clients that fetch a token
  themselves: OCI/Instant Client from 23.4 (documented for Windows/Linux, lab: macOS works too), JDBC thin with
  the Azure provider, ODP.NET managed/core, SQL Developer for VS Code from 25.4. A 19c client only reads a token
  from a file or gets it via the API.
- **Hard limits:** no administrative privileges (SYSDBA and the other SYS privileges), Entra groups only via
  App Roles (group assignment needs Entra ID P1), TCPS and DN matching mandatory, the database needs outbound
  HTTPS to the Entra key endpoint.
- **Lab-verified 2026-11-30** (26ai Free 23.26.3, SQLcl 26.3 on macOS, own Entra tenant): browser login with
  MFA, exclusive and shared mapping, global role from an App Role. The Unified Audit trail records the **Entra
  object ID** in `EXTERNAL_USERID`, not the UPN - see "Lab result".
- **Also lab-verified:** service-principal logon, proxy authentication (`TOKEN_GLOBAL_PROXY`), scheduler jobs
  of global users; connected-user DB links do not work; `SESSIONS_PER_USER` on a shared schema is shared by all
  mapped identities.
- **Token expiry and leavers:** the session outlives the token; after disabling in Entra the issued token still
  allows new logons until it expires (tested with a service principal and a user).
- **Entra outage:** the PDB caches the signing keys - logons with valid tokens keep working during an outage,
  but not after a PDB/instance restart (keys endpoint `login.windows.net`). 19c (19.27) works like 26ai.
- **Still open:** how long the database caches the public keys, group assignment and Conditional Access (need P1),
  Windows tools.

---

## Database prerequisites

### Release

| Item                            | 19c                                                                                      | 26ai                                                       |
| ------------------------------- | ---------------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| Server minimum                  | 19.18 per S19/S26 intro; 19.16 per [Reference][refrn19-type] and [New Features][nfcoa26] | all releases                                               |
| 21c                             | not supported                                                                            | -                                                          |
| Token v1 / v2                   | both documented in [S19 configuration][s19-config]                                       | both; v2 listed as 26ai feature in [New Features][nfcoa26] |
| Client fetches the token itself | no (19c client: file or API)                                                             | OCI-C/Instant Client 23.4+ ([DR26][dr26])                  |

The 19.16/19.18 contradiction is in Oracle's own documentation. **Recommendation:** treat 19.18 as the
supported floor and run the current RU. Oracle states that some features "will only exist in 26ai and will
not be backported" ([supported clients][s26-drivers]).

### Parameters

```sql
-- in the PDB (both parameters are modifiable per PDB, same value on all RAC instances)
ALTER SYSTEM SET IDENTITY_PROVIDER_TYPE = AZURE_AD SCOPE = BOTH;
ALTER SYSTEM SET IDENTITY_PROVIDER_CONFIG = '{
  "application_id_uri": "https://<tenant>.onmicrosoft.com/<db-app-client-id>",
  "tenant_id": "<tenant-id>",
  "app_id": "<db-app-client-id>"
}' SCOPE = BOTH;

-- disable
ALTER SYSTEM RESET IDENTITY_PROVIDER_CONFIG;
ALTER SYSTEM RESET IDENTITY_PROVIDER_TYPE;
```

Sources: [IDENTITY_PROVIDER_TYPE][refrn19-type], [IDENTITY_PROVIDER_CONFIG][refrn26-config],
[S19 configuration][s19-config]. `application_id_uri` is compared with the `aud` claim of the token.

**Lab-verified 2026-12-01:** a value set only in CDB$ROOT is **not** inherited - after `RESET` in the PDB the
parameter shows `NONE` there and token logons fail. Set both parameters in every PDB (PDB restart not tested).

### Network and TLS

- **Outbound HTTPS from the database host** to the Entra key endpoint. Oracle tests with
  `https://login.windows.net/common/discovery/keys` ([network/proxy 26ai][s26-proxy]). Port not stated;
  lab-verified: 443 (HTTPS, no proxy).
- **Proxy:** `http_proxy` in the listener environment, then restart the listener (not the database). RAC:
  `srvctl setenv database -env "http_proxy=..."`. `http_proxy` must be set even if `https_proxy` exists
  ([network/proxy 19c][s19-proxy]).
- **Trust store:** no database wallet for the outbound call; the database uses the system certificate store,
  tested with `UTL_HTTP.SET_WALLET('system:')` ([network/proxy 26ai][s26-proxy]). Lab-verified: the
  container's OS trust store was enough, no database wallet was configured for the outbound call.
- **Client to database: TCPS is mandatory**, one-way TLS is enough, mTLS is optional
  ([S19 configuration][s19-config]). `TLS_SERVER_DN_MATCH=ON` is required
  ([client registration 26ai][s26-client-reg]).
- **Key cache:** the database caches the Entra public key ([proxy/Power BI 26ai][s26-proxyauth]); the duration
  is not documented. **Lab 2026-12-01:** the cache survives an Entra outage but not a PDB close/open; the
  database fetches `https://login.windows.net/common/discovery/keys` (allow it in the firewall).
  Microsoft recommends refreshing the keys about every 24 hours ([access tokens][ms-tokens]).

---

## Entra ID side

### App registrations

- **Database app:** Application ID URI `https://<tenant FQDN>/<application (client) id>`, a scope (e.g.
  `session:scope:connect` - the name is free but one must exist), App Roles with a value without spaces
  ([S19 configuration][s19-config]).
- **Client app:** public client, redirect URI `http://localhost`; the client's `CLIENT_ID`, not the database
  app's, goes into `sqlnet.ora` ([client registration 26ai][s26-client-reg]).
- **Token v2:** `aud` carries only the app ID; the optional claim `upn` must be added for the interactive
  flow ([S19 configuration][s19-config]). A v2 token without `upn` or `roles` fails with
  [ORA-25725][ora-25725].
- **Token type:** Oracle documents only the OAuth2 **access token** ([S26 intro][s26-intro]). Lab-verified: an ID
  token (v2, `aud` = client app) is rejected with ORA-01017 and does not appear in the Unified Audit.

### Mapping

```sql
-- exclusive: one Entra user = one schema
CREATE USER peter_fitch IDENTIFIED GLOBALLY AS 'AZURE_USER=peter.fitch@example.com';
-- shared: all users holding the App Role share one schema
CREATE USER dba_shared IDENTIFIED GLOBALLY AS 'AZURE_ROLE=AZURE_DBA';
-- global role: privileges via App Role
CREATE ROLE widget_mgr IDENTIFIED GLOBALLY AS 'AZURE_ROLE=WidgetManagerGroup';
```

Source: [mapping 26ai][s26-mapping].

- **Groups only via App Roles.** Members of a group assigned to an App Role receive the role; guests and
  service principals can only be mapped via App Roles; global roles only from App Roles ([S19 intro][s19-intro]).
- **Group assignment to App Roles needs Entra ID P1/P2**, nested groups are not supported
  ([Microsoft: assign users and groups][ms-assign]).
- `AZURE_USER` matches the UPN - lab-verified with v1 tokens (`AZURE_USER=<upn>` logs on to the exclusive
  schema). Not stated in the documentation.

### MFA and Conditional Access

- Enforced by Entra when the token is acquired. Conditional Access needs Entra ID P1, risk-based policies P2;
  security defaults (basic MFA) are available in every tenant ([Conditional Access][ms-ca]).
- The database does not see the MFA: lab-verified `SYS_CONTEXT('USERENV','MFA_METHODS')` stays empty for an Entra
  login with MFA; the database validates signature, `aud` and expiry.

### Test tenant

Never test in a corporate or production tenant: a misscoped Conditional Access policy locks out mail and every
other app of that tenant. A dedicated lab tenant costs nothing beyond an optional licence.

The Entra objects of the lab (apps, App Roles, users, group, service principal) are created, previewed and removed by
`scripts/entra_lab_setup.sh` (`--dry-run`, `--delete --yes`; needs `az`, `op`, `jq`, `ENTRA_TENANT_ID`,
`ENTRA_DOMAIN`, `OP_VAULT`). It stops if `az` is logged in to another tenant than `ENTRA_TENANT_ID`.

#### What each licence tests

<!-- markdownlint-disable MD013 MD060 -->
| Test                                                                 | Free                                          | P1  | P2  |
| -------------------------------------------------------------------- | --------------------------------------------- | --- | --- |
| App registrations, App Roles, users assigned directly to an App Role | yes                                           | yes | yes |
| Exclusive and shared mapping, global roles                           | yes                                           | yes | yes |
| Service principal (client credentials, batch)                        | yes                                           | yes | yes |
| MFA via security defaults (tenant-wide, not per app)                 | yes                                           | yes | yes |
| Group assigned to an App Role (Joiner/Leaver via groups)             | no                                            | yes | yes |
| Conditional Access (MFA for the DB app only, compliant devices)      | no                                            | yes | yes |
| Risk-based policies (sign-in and user risk)                          | no                                            | no  | yes |
| Managed identity                                                     | needs an Azure VM, i.e. an Azure subscription |     |     |
<!-- markdownlint-restore -->

Sources: [App Roles][ms-approles], [assign users and groups][ms-assign], [Conditional Access][ms-ca].

#### How to get a lab tenant

1. **Is there a paid business tenant (M365 Business, Azure Pay-As-You-Go)?** Create a separate workforce
   tenant from it: Entra admin center, Manage tenants, Create. Only possible from a paid tenant; free and trial
   tenants cannot create more ([create tenant][ms-new-tenant]). The new tenant starts on Entra ID Free.
2. **Only a personal Microsoft account (M365 Personal/Family)?** It has no manageable tenant and cannot
   create one. Two ways, both need a credit card:
   - **M365 Business Premium trial (recommended):** sign up with a new work account
     (`admin@<name>.onmicrosoft.com`), so the admin is a cloud account from the start. One month, includes
     Entra ID P1 ([licensing][ms-licensing], [Business Premium][ms-bp]). Turn off recurring billing in the
     admin center on day one, otherwise the trial converts to a paid plan ([M365 business FAQ][ms-bfaq]).
   - **Azure free account** (offer `MS-AZR-0044P`, fallback Pay-As-You-Go `MS-AZR-0003P`): creates a Free
     tenant plus an Azure subscription, the only way to test managed identity. The portal button sometimes
     loops back to the portal; open `https://signup.azure.com/signup?offer=MS-AZR-0044P` directly in a
     private window. Then create a cloud-only Global Administrator and work with that account.
3. **M365 Developer Program:** E5 sandbox with P1, 90 days, limited to Visual Studio Pro/Enterprise,
   partner programmes (ISV Success, MAICPP) and Premier/Unified Support; MCA billing account with an active
   Azure subscription required ([developer program FAQ][ms-devprog]). More effort than 2, no extra coverage.

#### Premium time window

- **Business Premium trial:** one month of P1 from sign-up, not from the first test - create the tenant only
  when the lab days are planned.
- **Entra ID P2 trial:** 30 days, once per tenant, activated under Licenses, Get a free trial
  ([get started][ms-premium]). Activate it with a cloud-only admin, not with a personal Microsoft account
  (community reports, [Q&A][ms-qa-p2]). **Assumption:** it can follow the Business Premium trial in the same
  tenant - up to two months of premium in total.
- **After the trials** the tenant stays on Entra ID Free: users, groups, app registrations and direct App Role
  assignments remain. **Assumption:** existing Conditional Access policies stay but can no longer be edited.
- **Ad hoc for one month:** buy Entra ID P1 in the admin center with a **monthly** term - cancelable without
  penalty; an annual term billed monthly keeps charging until the term ends
  ([licensing FAQ][ms-licfaq], [cancel subscription][ms-cancel]). License only the admin and the test users.
  **Assumption:** the monthly term costs somewhat more than the annual price (community report); check the
  price in the admin center.

#### Custom domain

An own domain (e.g. `example.ch`) can be added as custom domain with a DNS TXT record, free on every tier
([add custom domain][ms-domain]); test users then log on with `user@example.ch`, as UPN = mail address in
most companies. Stop the M365 domain wizard after the TXT step ("I'll manage my own DNS records"): it
otherwise proposes MX, Autodiscover and SPF records that would move the domain's mail to Microsoft. A domain
can be verified in one tenant only; an unmanaged tenant created by an earlier self-service sign-up is taken
over by verifying the domain ([admin takeover][ms-takeover]).

---

## Client matrix

Status 2026-11-30. "Fetches token" = the client opens the browser or device-code flow itself.

<!-- markdownlint-disable MD013 MD060 -->
| Client                            | Support                   | Minimum                                                              | Flows                                                                                                                                 | Restrictions                                                          | Source                                               |
| --------------------------------- | ------------------------- | -------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- | ---------------------------------------------------- |
| SQL*Plus / Instant Client / OCI-C | yes                       | token file/API: 19.16+ (not 21c); fetches token: 23.4+               | `TOKEN_AUTH=AZURE_INTERACTIVE`, `AZURE_DEVICE_CODE`, `OAUTH` (file); 26ai: `AZURE_SERVICE_PRINCIPAL` with wallet                      | documented: Windows and Linux only - **lab: Instant Client 23.26.2 on macOS works too**; TCPS                               | [DR26][dr26], [OCI client credential][lnoci26]       |
| SQLcl                             | yes, via JDBC + Azure SDK | `sdk install jdbc-azure` documented in 25.1; lab-verified 26.3       | `AZURE_INTERACTIVE` (browser + MFA) lab-verified on macOS; **Assumption:** other flows as JDBC thin                                   | no SQLcl page documents `TOKEN_AUTH`                                  | [SQLcl sdk][sqlcl-sdk], lab 2026-11-30               |
| SQL Developer (desktop)           | not officially            | -                                                                    | lab 26.2 macOS: **thick driver works** (Instant Client 23.26.2, `jdbcoci`, browser login); thin + provider JARs ORA-18726 | MOS 3010989.1: ORA-01017 with 23.1.1+ and tokens; macOS thick: `java.library.path` in `product.conf`, `TNS_ADMIN`, executable `jspawnhelper` (Evidence 22) | [A-Team][ateam-sqldev], [MOS 3010989.1][mos-3010989] |
| SQL Developer for VS Code         | yes                       | 25.4                                                                 | `AZURE_INTERACTIVE` via TNS entry - lab-verified 26.3.1 (`jdbcthin`); the dialog has no Entra option, use Connection Type TNS | `sdk install jdbc-azure` with the extension SQLcl, reload window; repeat after an extension update; TCPS | [VS Code connect][vscode]                            |
| JDBC thin (ojdbc)                 | yes                       | 19.16+, 21.7/21.8+, 26ai                                             | token file, `accessToken`, `setTokenSupplier`; 26ai driver: interactive, device code, client credentials, managed identity, OBO, ROPC | token file: one JWT on one line                                       | [JDBC 26ai][jjdbc26]                                 |
| ojdbc-provider-azure              | yes                       | ojdbc 23.7+                                                          | service-principal, managed-identity, password, device-code, interactive, auto-detect                                                  | refreshes the token 1 min before expiry                               | [README][ojdbc-azure]                                |
| ODP.NET managed/core              | yes                       | 19.16+ / 21.7+; package `Oracle.ManagedDataAccess.Azure`             | `AzureInteractive`, `AzureDeviceCode`, `AzureServicePrincipal`, `AzureManagedIdentity`, `AzureDefault`, `OAuth`                       | not in ODP.NET unmanaged; user ID `/`                                 | [TokenAuthentication][odpnet]                        |
| python-oracledb                   | yes (thin + thick)        | `access_token` 1.1; `azure_tokens` plugin 3.0; managed identity 26.2 | service principal, managed identity, token file                                                                                       | no interactive flow; thick needs client 19.15+/21.7+                  | [authentication methods][pyora]                      |
| node-oracledb                     | yes                       | `accessToken` 6.3; plugin 6.8; managed identity 26.1                 | service principal, managed identity, token file                                                                                       | `externalAuth: true`, TCPS                                            | [authentication methods][nodeora]                    |
| Toad for Oracle                   | not documented            | -                                                                    | lab 2026 R2 macOS (Wine, bundled Windows Instant Client 23.7): `OAUTH` token file works, `AZURE_INTERACTIVE` ORA-25722 | Quest documents OAuth only for Databricks; uses OCI like SQL*Plus; on Windows a 23.4+ client should fetch the token itself (not tested) | [Quest KB][toad]                                     |
| RMAN                              | no                        | -                                                                    | -                                                                                                                                     | needs SYS privileges, which Entra users cannot have                   | [S26 intro][s26-intro]                               |
| Data Pump                         | yes (lab)                 | 26ai                                                                 | `expdp "/@alias"` with `TOKEN_AUTH=OAUTH` token file                                                                                  | lab-verified 2026-12-01, not documented                               | lab                                                  |
<!-- markdownlint-restore -->

### Configuration keys

From [DR26][dr26], in `sqlnet.ora` or in the `SECURITY` section of the connect descriptor (the descriptor
wins):

```text
TOKEN_AUTH = AZURE_INTERACTIVE
TENANT_ID = <tenant-id>
CLIENT_ID = <client-app-id>
AZURE_DB_APP_ID_URI = https://<tenant>.onmicrosoft.com/<db-app-client-id>
# REDIRECT_URI defaults to http://localhost:8400
```

Login: `connect /@alias`.

**DN match: set both names.** The thin driver (JDBC, SQLcl without `ORACLE_HOME`) reads `TLS_SERVER_DN_MATCH`; the
OCI client (SQL*Plus, SQLcl in a shell with `ORACLE_HOME` on an Instant Client, which then connects with
`jdbc:oracle:oci8`) reads `SSL_SERVER_DN_MATCH`. With only the TLS name the thick client stops with ORA-25704
("Token-based authentication requires client parameter SSL_SERVER_DN_MATCH=TRUE"; lab 2026-12-16, Instant Client
23.26 on macOS). Set both, in `sqlnet.ora` and in the `SECURITY` section of the alias:

```text
(SECURITY =
  (TLS_SERVER_DN_MATCH = ON)
  (SSL_SERVER_DN_MATCH = TRUE)
  (TOKEN_AUTH = AZURE_INTERACTIVE) ...)
```

```text
# sqlnet.ora
SSL_SERVER_DN_MATCH = TRUE
```

### Token file (19c clients, batch)

```bash
az login --tenant <tenant-id>
az account get-access-token --resource=<db_app_id_uri> --query accessToken --output tsv > ~/.oracle/token/token
chmod 700 ~/.oracle/token && chmod 600 ~/.oracle/token/token
# sqlnet.ora: TOKEN_AUTH=OAUTH, TOKEN_LOCATION=~/.oracle/token
```

- `TOKEN_LOCATION` has no default: a directory (file name `token`) or a full path
  ([examples 26ai][s26-examples]). The file holds one JWT on one line ([JDBC 26ai][jjdbc26]).
- Oracle's example writes with `>>`; after a second run the file has two lines. Use `>`.
- No Oracle client reads the Azure CLI token cache directly (**Assumption**, nothing documented).

---

## Limits

- **Administrative privileges:** SYSDBA, SYSOPER, SYSBACKUP, SYSDG, SYSKM and SYSRAC are not supported for
  Entra users ([S26 intro][s26-intro]). DBA operations with SYS privileges stay on local accounts or CMU.
- **Batch and service accounts:** client credentials ("applications that connect as themselves") are
  supported; service principals only via App Role, i.e. shared schema ([S19 intro][s19-intro]). Managed
  identity needs an Entra-managed host such as an Azure VM ([direct retrieval 19c][dr19]). Batch
  pattern lab-verified on 26ai: client-credentials token into a file, SQL*Plus with `TOKEN_AUTH=OAUTH` and
  `TOKEN_LOCATION` logs on without a browser; the token refresh (cron) is the job's responsibility.
- **Database links:** not mentioned in the Entra chapter. `CONNECT TO CURRENT_USER` needs a global user in an
  LDAP directory, i.e. EUS ([CREATE DATABASE LINK][sqlrf-dblink]); OCI IAM on ADB does not support current-user
  links ([ADB IAM][adb-iam]). **Lab-verified 2026-12-01:** a connected-user link from a token session fails with
  ORA-01017 on the remote side - the token is not passed on. Use fixed-user links (or a separate technical account).
- **Scheduler jobs:** MOS 2964681.1 ("Scheduler Job Is Failing Because User Authentication Is GLOBAL/EUS",
  19.15+) ([MOS 2964681.1][mos-2964681]). **Lab-verified 2026-12-01 (26ai 23.26.3):** PL/SQL jobs owned by the
  shared and by the exclusive Entra user run in the background with `SUCCEEDED` - the MOS issue did not occur.
  19c not measured.
- **Proxy authentication:** supported via the mapped schema: `ALTER USER <target> GRANT CONNECT THROUGH
  <global_schema>;`, then `CONNECT [<target>]/@alias` ([proxy 19c][s19-proxyauth]). **Lab-verified 2026-12-01:**
  works with a service-principal token; `SESSION_USER` = target, `PROXY_USER` = shared schema,
  `AUTHENTICATION_METHOD` = **`TOKEN_GLOBAL_PROXY`** (not `TOKEN_GLOBAL`).
- **Token lifetime:** Entra default 60-90 minutes (random), with Continuous Access Evaluation 20-28 hours
  ([access tokens][ms-tokens]); configurable 10 minutes to 1 day via policy, not for managed identities
  ([token lifetimes][ms-ctl]). An expired token fails at logon with [OCI-25708][oci-25708].
  **Lab-verified 2026-12-01:** the token is checked at logon only - a session ran 50 minutes past token expiry
  and new queries kept working. **Leaver (lab, service principal disabled in Entra):** no new token from Entra,
  but the already issued token still allows **new** DB logons until it expires, and open sessions keep working.
  The same holds for a disabled **user** (evidence row 26).
  Limit with profile `CONNECT_TIME` / `IDLE_TIME`, short token lifetimes, or end sessions on the DB side.
- **Availability:** without Entra no new tokens, so no new logons once client tokens expire. Valid tokens keep
  working while the PDB holds the keys in its cache; a restart during the outage blocks every token logon
  (lab, evidence row 27). Plan a break-glass account (local or CMU).
- **Platforms:** client-side Entra support is documented for Windows and Linux only ([New Features][nfcoa26]).
  **Lab 2026-12-01:** SQL*Plus from Instant Client 23.26.2 for macOS fetched the token via browser - works, but
  not documented, so not a supported configuration.

### Unified Audit and session context

- `SYS_CONTEXT('USERENV','AUTHENTICATION_METHOD')` = `TOKEN_GLOBAL`, with proxy: `PROXY_USER` = mapped schema
  ([proxy 19c][s19-proxyauth]).
- `IDENTIFICATION_TYPE` = `GLOBAL EXCLUSIVE` or `GLOBAL SHARED` ([SYS_CONTEXT 19c][sqlrf19-ctx]).
- `UNIFIED_AUDIT_TRAIL`: `DBUSERNAME` = database user (for shared mapping the shared schema),
  `EXTERNAL_USERID` = external user name for network/external authentication, `APPLICATION_ID` = ID of the
  application in the IAM system "such as MSEI" ([UNIFIED_AUDIT_TRAIL 26ai][refrn26-uat]).
- **Lab-verified values** (26ai Free 23.26.3, v1 access token, 2026-11-30):

<!-- markdownlint-disable MD013 MD060 -->
| Where                     | Exclusive (`AZURE_USER=`)                                      | Shared (`AZURE_ROLE=`)         |
| ------------------------- | -------------------------------------------------------------- | ------------------------------ |
| `SESSION_USER`            | exclusive schema                                               | shared schema                  |
| `AUTHENTICATION_METHOD`   | `TOKEN_GLOBAL`                                                 | `TOKEN_GLOBAL`                 |
| `AUTHENTICATED_IDENTITY`  | UPN                                                            | UPN                            |
| `ENTERPRISE_IDENTITY`     | Entra object ID of the user                                    | Entra object ID of the user    |
| `IDENTIFICATION_TYPE`     | `GLOBAL EXCLUSIVE`                                             | `GLOBAL SHARED`                |
| UAT `DBUSERNAME`          | exclusive schema                                               | shared schema - not the person |
| UAT `EXTERNAL_USERID`     | Entra object ID                                                | Entra object ID                |
| UAT `GLOBAL_USERID`       | empty                                                          | empty                          |
| UAT `AUTHENTICATION_TYPE` | `(TYPE=(NETWORK SERVICE));(CLIENT ADDRESS=((PROTOCOL=tcps)...` | same                           |
<!-- markdownlint-restore -->

- **Consequence:** the person is identifiable in the audit trail, but only as object ID - audit reports and
  SIEM need a lookup object ID to UPN (Microsoft Graph, IAM system). The UPN is visible at runtime in
  `SYS_CONTEXT('USERENV','AUTHENTICATED_IDENTITY')`.
- `APPLICATION_ID` does **not exist** in `UNIFIED_AUDIT_TRAIL` of 23.26.3 (ORA-00904), although the 26ai
  Reference lists it - a later RU, **Assumption**.
- 19c (19.27) logon lab-verified (evidence row 28), audit values not measured. **Assumption:** same values, by
  analogy with OCI IAM on 19c, where `EXTERNAL_USERID`
  carries the OCID ([UNIFIED_AUDIT_TRAIL 19c][refrn19-uat]).

### Known issues

- [ORA-25725][ora-25725]: v2 token without `upn` or `roles`.
- [OCI-25726][oci-25726]: invalid `AZURE_CREDENTIALS`.
- MOS 3010989.1: ORA-01017 with SQL Developer 23.1.1+ and Azure AD tokens ([MOS][mos-3010989]).
- Power BI SSO needs server 19.20+ ([proxy/Power BI 26ai][s26-proxyauth]).

---

## Comparison with Kerberos + CMU

Lab basis for the fallback: oci-labs [runbook-ad-cmu-lab.md](https://github.com/oehrlis/oci-labs/blob/main/docs/runbook-ad-cmu-lab.md).

<!-- markdownlint-disable MD013 MD060 -->
| Aspect               | Entra ID OAuth2                                                            | Kerberos + CMU                                                                                                                                                                                                      |
| -------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Directory            | Entra ID (cloud)                                                           | on-prem Active Directory, since 18.1 ([CMU intro][cmu-intro])                                                                                                                                                       |
| SSO                  | browser/device code; seamless only with 23ai+/26ai clients or JDBC/ODP.NET | Windows domain logon, `SQLNET.KERBEROS5_CC_NAME=OSMSFT://` ([Kerberos][krb-enable])                                                                                                                                 |
| MFA                  | yes, Entra Conditional Access (P1)                                         | not by itself; native DB MFA separately                                                                                                                                                                             |
| Administrative users | no                                                                         | yes, exclusive mapping ([CMU intro][cmu-intro])                                                                                                                                                                     |
| Groups               | via App Roles only, group assignment P1                                    | AD groups directly on shared schema and global roles                                                                                                                                                                |
| DB links             | not documented, current-user very likely not                               | fixed and connected user yes, current user no ([CMU intro][cmu-intro]); Kerberos links need delegation, Credential Guard blocks TGT forwarding, 19.30 adds constrained delegation ([Kerberos DB links][krb-dblink]) |
| Infrastructure       | outbound HTTPS from DB, TCPS listener + certificates, app registrations    | AD service account, keytab per DB, krb5.conf, for password logon a password filter on every DC ([CMU config][cmu-config])                                                                                           |
| Operational risk     | Entra outage stops new logons; key rotation handled by Entra               | keytab/SPN maintenance, DC reachability, clock skew; password filter on DCs                                                                                                                                         |
| Client coverage      | uneven (see matrix), macOS only via Java/thin                              | broad: every OCI/JDBC client with Kerberos                                                                                                                                                                          |
| Audit identity       | `EXTERNAL_USERID` = Entra object ID (lab-verified)               | Kerberos principal / AD DN (**Assumption**, test as well)                                                                                                                                                           |
<!-- markdownlint-restore -->

**Rule of thumb:** Entra OAuth fits when the users are cloud identities, MFA via Conditional Access is
required and the client landscape is current (JDBC/ODP.NET apps, 23ai+/26ai clients, VS Code). Kerberos + CMU
fits a Windows-domain landscape with older clients, DBA accounts and DB links. Both can coexist on one
database (**Assumption**, to be verified: no documented exclusion of `IDENTITY_PROVIDER_TYPE` and CMU
`LDAP_DIRECTORY_ACCESS`).

---

## Lab plan

### Scope

Minimal end-to-end test: one database, one client with browser login, one exclusive and one shared mapping,
one audit record that shows the identity.

- **Database:** `seclab`, container `db26` (26ai Free 23.26.3). TCPS wallet and listener on 2484
  via the image's `setup/` and `startup/` hooks, no own init layer. Option db19 (19.27) afterwards.
- **Tenant:** a dedicated Entra test tenant, never a corporate tenant (see "Test tenant").
- **Client on macOS:** SQLcl with `jdbc-azure` (Java) or SQL Developer for VS Code 25.4+; Instant Client 23.26
  for macOS also works (not documented), including SQL Developer Desktop with the thick driver
  (Evidence 22). Fallback: token file via `az` CLI and JDBC.

### Steps

1. **Entra:** register the database app (Application ID URI, scope, App Roles `DB_SHARED`, `DB_READ`),
   register the client app (public client, redirect `http://localhost`), create a test user, assign the
   App Roles directly to the user (Entra ID Free). Optional: `accessTokenAcceptedVersion=2` and `upn` claim.
2. **seclab db26, TCPS:** `orapki` wallet with a self-signed server certificate in a setup hook, listener
   endpoint TCPS 2484, port mapping `127.0.0.1:2484` in `compose.yml`.
3. **Outbound check:** from the container `UTL_HTTP` against the key endpoint with `SET_WALLET('system:')`
   and a temporary ACL, remove the ACL afterwards.
4. **Parameters in `LABPDB1`:** `IDENTITY_PROVIDER_TYPE`, `IDENTITY_PROVIDER_CONFIG`.
5. **Mapping:** `AZURE_USER=` (exclusive), `AZURE_ROLE=DB_SHARED` (shared), global role
   `AZURE_ROLE=DB_READ`.
6. **Audit:** a policy on `LOGON` for the mapped users (paired with `NOAUDIT`), connect, then read
   `DBUSERNAME`, `EXTERNAL_USERID`, `GLOBAL_USERID`, `AUTHENTICATION_TYPE`, `APPLICATION_ID` and
   `SYS_CONTEXT('USERENV', ...)` for `AUTHENTICATED_IDENTITY`, `ENTERPRISE_IDENTITY`, `AUTHENTICATION_METHOD`.
7. **Client:** VS Code/SQLcl TNS entry with `PROTOCOL=TCPS`, `TOKEN_AUTH=AZURE_INTERACTIVE`, `TENANT_ID`,
   `CLIENT_ID`, `AZURE_DB_APP_ID_URI`; plus the token-file path with `az account get-access-token`.
8. **Limits tests:** session after token expiry (short token lifetime policy or wait > 90 min), proxy
   authentication, connected-user DB link db26 to db19, scheduler job owned by a global user.

### Lab result 2026-11-30

Steps 1-7 done in about half a day (estimate: 2.5 d for the same scope). Implementation:
[seclab README](../labs/seclab/README.md) "Optional: TCPS and Microsoft Entra ID token logon"; measurements:
[evidence](evidence/entra-oauth-2026-12/README.md).

- **Tenant:** own lab tenant (Azure free account, own domain as custom domain, Entra ID Free). DB app with
  Application ID URI `https://<own-domain>/<app-id>` (verified custom domain works as URI), scope, App Roles
  `DB_SHARED` / `DB_READ`, optional claim `upn`, v1 tokens; public client app with admin consent; two test
  users, roles assigned directly.
- **TCPS:** the image's own `configTcps.sh` (self-signed `CN=localhost`, port 2484). It rebuilds wallet and
  certificate on every call - the lab hook calls it only while no wallet exists, so clients keep trusting the
  certificate across restarts (verified after a container recreate: same SHA256 fingerprint). The generated
  client `sqlnet.ora` uses `DIRECTORY = ./` (ORA-28759 when not run from the wallet directory).
- **Outbound:** the container reached the Entra key endpoint without proxy (HTTP 200); no database wallet for
  the outbound call was needed - confirms the system trust store.
- **Database:** parameters in the PDB, `LUKE` (`AZURE_USER=`), `EMPIRE` (`AZURE_ROLE=DB_SHARED`), role
  `EMPIRE_READ` (`AZURE_ROLE=DB_READ`), LOGON audit policy. `NOAUDIT POLICY` must repeat the `BY <user>` clause
  (ORA-46361 otherwise). 26ai also has a parameter `IDENTITY_PROVIDER_OAUTH_CONFIG` (empty, not needed).
- **Clients:** SQLcl 26.3 on macOS after `sdk install jdbc-azure` (ojdbc-provider-azure 1.1.0), TNS alias with
  `TOKEN_AUTH=AZURE_INTERACTIVE` - browser login with MFA works; `AZURE_DEVICE_CODE` with SQL*Plus 23.26 inside
  the container as well. Redirect URI `http://localhost` covers the default `http://localhost:8400`.
- **Mapping:** exclusive and shared both work; the global role arrives as session role. Audit values: see
  "Unified Audit and session context".
- **Service principal (2026-12-01):** app registration with a client secret, App Role `DB_SHARED` assigned to
  the service principal, token via client credentials (`scope=<app-id-uri>/.default`, v1 token with
  `roles: [DB_SHARED]`), SQL*Plus with `TOKEN_AUTH=OAUTH` and `TOKEN_LOCATION` - logs on to the shared schema
  without a browser. `AUTHENTICATED_IDENTITY`, `ENTERPRISE_IDENTITY` and UAT `EXTERNAL_USERID` carry the
  **application (client) ID**, not the service principal's object ID. No global role: the service principal holds
  only `DB_SHARED`.
- **Session limit on a shared schema (2026-12-01):** profile with `SESSIONS_PER_USER 1` on the shared schema; one
  session held by the service principal, a second service-principal logon and an interactive logon of a different
  Entra user both fail with ORA-02391. The limit counts per database user - **all identities mapped to a shared
  schema share one limit**. The failed logon is audited with the person's object ID and `RETURN_CODE 2391`.
  **Assumption:** the same applies to CMU shared global users (same `IDENTIFIED GLOBALLY` shared-schema mechanism).
- **macOS thick client (2026-12-01):** SQL*Plus 23.26.2 from Instant Client for macOS and SQLcl via
  `jdbc:oracle:oci8` both logged on with the browser flow - although the documentation lists Entra client support for
  Windows and Linux only. Works, not documented. `MFA_METHODS` stays empty: the DB does not see the Entra MFA.
- **Limits tests (2026-12-01, service principal, no browser):** proxy authentication works
  (`TOKEN_GLOBAL_PROXY`), connected-user DB link fails (ORA-01017), scheduler jobs of global users succeed - details
  in "Limits".
- **Token expiry (2026-12-01):** service-principal session with a token valid until 09:51 UTC, heartbeat until
  10:41 UTC, new query after expiry succeeded - the session outlives the token (evidence row 17).
- **Toad and device code (2026-12-01):** Toad for Oracle on macOS works only with a token file (evidence row 23);
  the device-code flow was blocked by Security Defaults (AADSTS530035, row 24) - plan the browser login.
- **Also tested 2026-12-01:** SQL Developer for VS Code (row 25), disabled user (26), Entra outage and key cache
  (27), 19c (28).
- **Not yet tested:** group assignment and Conditional Access (P1 trial), Toad under Windows, DBeaver/MSTR, CMU
  coexistence.

### Effort estimate

Estimates, based on the documented steps; not yet measured.

<!-- markdownlint-disable MD013 MD060 -->
| Work package                                               | Lab (own tenant) | Customer PoC Q1                            |
| ---------------------------------------------------------- | ---------------- | ------------------------------------------ |
| Entra app registrations, App Roles, test users             | 0.5 d            | 0.5-1 d (customer Entra admins, approvals) |
| TCPS listener, certificates                                | 0.5 d            | 0.5-1 d (customer PKI)                     |
| Outbound 443 / proxy, parameters, mapping                  | 0.5 d            | 0.5-1 d (firewall change)                  |
| One client with browser login                              | 0.5 d            | 0.5 d per client type                      |
| Audit and limits tests (expiry, DB link, scheduler, proxy) | 1 d              | 1 d                                        |
| Documentation, result                                      | 0.5 d            | 1 d                                        |
| **Total**                                                  | **3-3.5 d**      | **4-6 d** plus customer lead times         |
<!-- markdownlint-restore -->

---

## Sources

[s19-intro]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/introduction-oracle-database-integration-microsoft-entra-id-azure-ad.html
[s26-intro]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/introduction-oracle-database-integration-microsoft-entra-id-azure-ad.html
[s19-config]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/configuring-oracle-database-microsoft-entra-id-integration.html
[s26-drivers]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/supported-client-drivers-entra-ad-connections.html
[s26-mapping]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/mapping-oracle-database-schemas-and-roles.html
[s26-client-reg]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/registering-client-entra-id-application-registration.html
[s26-examples]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/examples-retrieving-entra-id-oauth2-tokens-oracle-database-client.html
[s19-proxy]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/creating-network-proxy-database-connect-internet.html
[s26-proxy]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/creating-network-proxy-database-connect-internet.html
[s19-proxyauth]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/configuring-microsoft-entra-id-proxy-authentication.html
[s26-proxyauth]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/configuring-microsoft-entra-id-proxy-authentication.html
[dr19]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/enabling-clients-directly-retrieve-entra-id-tokens.html
[dr26]: https://docs.oracle.com/en/database/oracle/oracle-database/26/dbseg/enabling-clients-directly-retrieve-entra-id-tokens.html
[nfcoa26]: https://docs.oracle.com/en/database/oracle/oracle-database/26/nfcoa/authentication.html
[refrn19-type]: https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/IDENTITY_PROVIDER_TYPE.html
[refrn26-config]: https://docs.oracle.com/en/database/oracle/oracle-database/26/refrn/IDENTITY_PROVIDER_CONFIG.html
[refrn19-uat]: https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/UNIFIED_AUDIT_TRAIL.html
[refrn26-uat]: https://docs.oracle.com/en/database/oracle/oracle-database/26/refrn/UNIFIED_AUDIT_TRAIL.html
[sqlrf19-ctx]: https://docs.oracle.com/en/database/oracle/oracle-database/19/sqlrf/SYS_CONTEXT.html
[sqlrf-dblink]: https://docs.oracle.com/en/database/oracle/oracle-database/26/sqlrf/CREATE-DATABASE-LINK.html
[lnoci26]: https://docs.oracle.com/en/database/oracle/oracle-database/26/lnoci/oci-driver-support-ms-ei-client-credential-flow.html
[jjdbc26]: https://docs.oracle.com/en/database/oracle/oracle-database/26/jjdbc/client-side-security.html
[odpnet]: https://docs.oracle.com/en/database/oracle/oracle-database/26/odpnt/ConnectionTokenAuthentication.html
[sqlcl-sdk]: https://docs.oracle.com/en/database/oracle/sql-developer-command-line/25.1/sqcug/sdk.html
[vscode]: https://docs.oracle.com/en/database/oracle/sql-developer-vscode/26.1/sqdnx/connecting-your-database.html
[ojdbc-azure]: https://github.com/oracle/ojdbc-extensions/blob/main/ojdbc-provider-azure/README.md
[pyora]: https://python-oracledb.readthedocs.io/en/latest/user_guide/authentication_methods.html
[nodeora]: https://node-oracledb.readthedocs.io/en/latest/user_guide/authentication_methods.html
[toad]: https://support.quest.com/kb/4381626/how-to-connect-to-databricks-using-entra-id-authentication-
[ateam-sqldev]: https://www.ateam-oracle.com/post/seamless-database-authentication-with-sqldeveloper-23c-jdbc-drivers-and-azure-entra-id
[mos-3010989]: https://support.oracle.com/knowledge/Middleware/3010989_1.html
[mos-2964681]: https://support.oracle.com/knowledge/Oracle%20Database%20Products/2964681_1.html
[ora-25725]: https://docs.oracle.com/en/error-help/db/ora-25725
[oci-25708]: https://docs.oracle.com/en/error-help/db/oci-25708
[oci-25726]: https://docs.oracle.com/en/error-help/db/oci-25726
[adb-iam]: https://docs.oracle.com/en-us/iaas/autonomous-database/doc/mdw-using-iam-external-authorization-autonomous-database.html
[cmu-intro]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/introduction-centrally-managed-users-microsoft-active-directory.html
[cmu-config]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/configuring-oracle-database-microsoft-active-directory-integration.html
[krb-enable]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/enabling-kerberos-authentication.html
[krb-dblink]: https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/how-use-database-links-kerberos.html
[ms-tokens]: https://learn.microsoft.com/en-us/entra/identity-platform/access-tokens
[ms-ctl]: https://learn.microsoft.com/en-us/entra/identity-platform/configurable-token-lifetimes
[ms-assign]: https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/assign-user-or-group-access-portal
[ms-approles]: https://learn.microsoft.com/en-us/entra/identity-platform/howto-add-app-roles-in-apps
[ms-ca]: https://learn.microsoft.com/en-us/entra/identity/conditional-access/overview
[ms-new-tenant]: https://learn.microsoft.com/en-us/entra/fundamentals/create-new-tenant
[ms-devprog]: https://learn.microsoft.com/en-us/office/developer-program/microsoft-365-developer-program-faq
[ms-licensing]: https://learn.microsoft.com/en-us/entra/fundamentals/licensing
[ms-bp]: https://learn.microsoft.com/en-us/microsoft-365/admin/security-and-compliance/m365b-security-overview
[ms-bfaq]: https://www.microsoft.com/en-us/microsoft-365/business/microsoft-365-frequently-asked-questions
[ms-premium]: https://learn.microsoft.com/en-us/entra/fundamentals/get-started-premium
[ms-qa-p2]: https://learn.microsoft.com/en-us/answers/questions/1660363/how-do-i-activate-a-free-entra-id-p2-on-my-trial-s
[ms-licfaq]: https://www.microsoft.com/licensing/faqs/5
[ms-cancel]: https://learn.microsoft.com/en-us/microsoft-365/commerce/subscriptions/cancel-your-subscription
[ms-domain]: https://learn.microsoft.com/en-us/entra/fundamentals/add-custom-domain
[ms-takeover]: https://learn.microsoft.com/en-us/entra/identity/users/domains-admin-takeover

Not fetchable during research (403/login): blogs.oracle.com, ateam-oracle.com, MOS notes - cited by title
from search results only.
