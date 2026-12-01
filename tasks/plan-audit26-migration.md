# Plan - audit26: rest of the migration from ora-db-audit-eng (labs-M3)

Status: decided 2026-12-01 (Stefan): 1 yes, 2 consumer, 3 as backlog task. Tasks: `tasks/open-work.md`,
section "audit26 - Rest der Migration". Source: `ora-db-audit-eng/lab/db/config/auditlab/setup/` and `.../common/`,
`ora-db-audit-eng/lab/app/`.

Rule from `labs/audit26/README.md` and the lab architecture: the lab delivers a known, policy-free start state;
policy definitions and the audit concept (ODB naming, context, DBA/audit accounts) stay with the consumer.

## Old setup steps 20-35 against audit26

<!-- markdownlint-disable MD013 MD060 -->
| Step | What it does | audit26 today | Proposal | Reason |
| --- | --- | --- | --- | --- |
| 20 `create_roles` | CDB common + PDB local roles: concept roles (`C##ODB_ROLE_DBA`, audit roles) and app roles (`R_DB_CONN`, `R_TVD_HR_RW/BATCH/RD`, `R_SCOTT_*`) | - | **split**: app roles -> lab, concept roles -> consumer | the app roles are needed by the app accounts the simulator connects with; the concept roles belong to the audit concept |
| 21 `create_schema_tvd_hr` | TVD_HR in AUDITPDB1 | `14_create_tvd_hr_auditpdb1.sql` | done | - |
| 22 `create_schema_scott` | SCOTT in AUDITPDB1 | `13_create_scott_auditpdb1.sql` | done | - |
| 23 `create_app_users` | `TVD_HR_APPUSER`, `SCOTT_APPUSER`, `TVD_HR_APPBATCH`, `SCOTT_APPBATCH`, profile `P_LAB_APP` (`FAILED_LOGIN_ATTEMPTS UNLIMITED`, also on TVD_HR/SCOTT) | - | **lab** (new setup hook in `labs/audit26/setup/db26/`) | the app simulator (default `APP_USER=TVD_HR_APPUSER`) becomes a service of the lab; without these accounts it cannot connect |
| 24 `create_dba_users` | `C##ODB_DBA1/2` with `C##ODB_ROLE_DBA` | - | **consumer** | personal DBA accounts of the ODB concept; a demo creates them and `make reset` removes them |
| 25 `create_audit_users` | `C##ODB_AUDIT1/2`, CONNECT + AUDIT_VIEWER etc. | - | **consumer** | same |
| 29 `set_passwords` | passwords of all accounts from `ORACLE_PWD` | `15_create_lab_users_auditpdb1.sh` (LAB_ADMIN, LAB_USER) | **lab for the app accounts** (extend 15 or the new hook), consumer for its own accounts | passwords from `ORACLE_PWD`, no own secret |
| 30 `deploy_audit_policies` | `ODB_*` policies | - (no lab policies) | **consumer** | stated in the lab README: policies stay with the consumer |
| 31 `enable_audit_policies` | enable ODB V2 policies | - | **consumer** | same, AUDIT/NOAUDIT pair in the demo |
| 32 `create_odbdba_schema` | local DBA schema ODBDBA | - | **consumer** | part of the concept |
| 33 `create_audit_context` | application context `ODB_AUDIT_CTX` | - | **consumer** | part of the concept, used by the `WHEN` conditions |
| 34 `enable_audit_context_capture` | `AUDIT CONTEXT` for `ODB_AUDIT_CTX` | - | **consumer** | same, pair with `NOAUDIT CONTEXT` |
| 35 `setup_wallet` | auto-login wallet with the four app credentials, tnsnames aliases for `sqlplus /@<alias>` | `01_setup_network_wallet.sh` (only keeps the wallet dir persistent, no credentials) | **decision**: lab or consumer | the simulator connects with user + password (`simulate.py`), the wallet aliases serve manual test scripts of ora-db-audit-eng |
<!-- markdownlint-restore -->

## Open decisions (Stefan)

1. **Decided 2026-12-01: yes.** App accounts (step 23 + app roles from 20 + passwords) in the lab, as one setup
   hook `17_create_app_users_auditpdb1.sh` (built 2026-12-01, password `LAB_APP_PWD` like the other lab accounts
   instead of `ORACLE_PWD`), because the simulator will be a lab service
2. **Decided 2026-12-01: consumer.** Wallet credentials for the app aliases (step 35): as a demo prerequisite in
   ora-db-audit-eng (the lab keeps only the persistent wallet directory); lab only if more than one consumer needs
   the aliases
3. **Decided 2026-12-01: backlog task** (`tasks/open-work.md`, Backlog). Consumer part (20 concept roles, 24,
   25, 30-34): one demo setup in `ora-db-audit-eng/sql/` with `requires: audit26` and a cleanup (or
   `make reset LAB=audit26`) - built in an ora-db-audit-eng session

## Consequence for the other two tasks

- App simulator as a service in `labs/audit26`: depends on decision 1 (accounts) - build after it
- Replace `ora-db-audit-eng/lab`: only after the consumer part (3) exists there and the purge test is done
