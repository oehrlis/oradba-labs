# Changelog

All notable changes to this project are documented here. Format based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versioning per [SemVer](https://semver.org/).

## [Unreleased]

### Security

- Public repo: `tasks/`, `.claude/aitk.toml`, `CLAUDE.local.md`, `prompts/` and `.mcp.json` are gitignored and
  `tasks/` plus `aitk.toml` untracked (`git rm --cached`, files stay local; Rule claude-code "Public Repos",
  leak scan 2026-12-03 by ai-toolkit-1). No history rewrite (decision Stefan). Public docs no longer name
  `tasks/` files
- `tasks` can be a symlink to a local working-notes folder; `.gitignore` matches `tasks`
  without the trailing slash, which only matches directories, not the symlink

### Added

- CI: `.github/workflows/check.yml` runs the checks of `make check` (`make lint`, `make secrets`) on push to main
  and on pull requests. shellcheck 0.12.0, markdownlint-cli 0.50.1 and gitleaks 8.30.1 are pinned (the binaries by
  SHA-256), actions by commit SHA, `permissions: contents: read`, no secret. DBSAT follow-ups (secret check of the
  collection JSON, image rows in `docs/dbsat.md`) were already in place since the DBSAT fix commit
- `.gitleaks.toml`: path allowlist for the fake fixture passwords of `tests/tde26_demo_test.sh` (the history scan
  flagged an older fixture value, which would have kept the new CI red); the config uses `[[allowlists]]` only
- Lab `tde26` (26ai Free 23.26.3, CDB `FREE` + `TDEPDB1`, ports 1579/1580, answers 6-11 of 2026-12-28): TDE
  starting point without keystore and `WALLET_ROOT`; own short demo blocks 0-4 in `labs/tde26/demo/` (clear text,
  `WALLET_ROOT` + planned restart + password keystore + online encryption, closed keystore after a restart,
  auto-login and local auto-login with wallet transport to a second container, rekey / keystore backup / lost
  wallet); `run_block.sh` hands the keystore password (generated `TDE_KEYSTORE_PWD` in `lab.env`) to sqlplus on stdin
  for tests, on stage the blocks ask with `ACCEPT ... HIDE`; second container `db26b` only with
  `COMPOSE_PROFILES=dev`; `demos/tde` on seclab unchanged. Not run against a real lab: see the open points in the
  lab README. 19c (`tde19`) deliberately later
- `make golden LAB=<lab>` and `make reset` for labs with `LAB_RESET=copy` (only `tde26`): reset by cold copy of the
  finished data directory instead of flashback (`common/scripts/lab_copy.sh` in a one-off container, containers
  stopped cleanly with exit code 0 as precondition, question before the reset, `YES=1` / `--yes` skips it,
  `make golden` refuses a database with `WALLET_ROOT`). `labctl.sh` knows the service `db26b`; `lab_verify.sh`
  has `VERIFY_PROFILE=copy` (no restore point, no recovery area check). `make fra` on such a lab does nothing and
  says so. Tests with stand-ins: `tests/lab_copy_test.sh` (10), `tests/labctl_copy_test.sh` (13),
  `tests/tde26_demo_test.sh` (17), in `make test`. Session decisions (reversible): the copy lives under
  `<LAB_DATA_BASE>/<lab>/golden/<db>` and goes with `make down PURGE=1`; NOARCHIVELOG for the lab; no `SYSKM`
  account and no block 5 (clone independence) in this first cut
- `scripts/lab_runtime_check.sh` and `docs/runtime-check.md`: compare docker, podman and colima for a lab (default
  base19): version, rootless, image architecture, compose tool, owner and type of the bind-mounted data in the
  container, healthcheck, time of the first creation and of a later start; Markdown table via `report`. `collect`
  is read only, `time` runs `make up` and needs `--yes`; unreadable values are `SKIP: <reason>`, colima refuses
  Docker Desktop numbers (docker context). `tests/lab_runtime_check_test.sh` (18 checks) against stand-ins, in
  `make test`. Not run against a real Podman, Colima or lab. Session decisions (reversible): results kept per
  runtime under `~/.cache/oradba-labs/runtime-check`; `time create` refuses a non-empty data directory instead of
  purging it; no new make target
- `lab_fra_check.sh --hold-full` / `make fra-check LAB=<lab> HOLD_FULL=1` (answer 3a, Stefan 2026-12-28): like
  `--simulate-full`, but the area stays full until `make fra LAB=<lab>` clears it - for testing the repair at the
  start. Always asks first (`--yes` skips; no terminal and no `--yes` = refused), names the lab and the clean-up
  command, `HOLD_FULL` other than 1/0/true/false/yes/no is an error, unknown options exit 2. Six new checks in
  `tests/lab_fra_check_test.sh` against the docker stand-in. Not run against a real lab. Session decision
  (reversible): when the area does not fill within the switch limit, nothing is held and the rollback runs
- `common/scripts/lab_fra_check.sh` / `make fra-check LAB=<lab>`: read-only check of the recovery area for the lab
  run (container state, size against `LAB_FRA_SIZE`, usage, hook messages in the container log, spfile location,
  `LAB_BASELINE`), PASS / FAIL / SKIP per check, exit 1 on any FAIL or SKIP. `SIMULATE_FULL=1` / `--simulate-full`
  fills the area on purpose (size = usage, log switches), asks first (`--yes` skips) and always rolls back; reset,
  rebuild, down and up are never run, the script names them. `tests/lab_fra_check_test.sh` (17 checks) against a
  stand-in for docker, in `make test`. Not run against a real lab. Session decisions (reversible): the script lives
  in `common/scripts/` next to `lab_fra.sh`; the simulation rolls back at once - a full area left standing for the
  offline-repair test (stop the container by hand) is not offered
- seclab db26: recovery area no longer fills up (ORA-19809 / ORA-16038, instance stopped at the start; decision
  Stefan 2026-12-27). Startup hook `80_recovery_area.sh` runs `common/scripts/lab_fra.sh`: fixed
  `db_recovery_file_dest_size` (`LAB_FRA_SIZE`, default 20G, raised to usage + 25 % with a WARN) and deletion of
  the archived logs generated after `LAB_BASELINE` at every start (`LAB_FRA_PURGE`, default true). An already full
  area: `make fra LAB=<lab>` / `labctl.sh fra` repairs a stopped database in a one-off container (STARTUP MOUNT,
  `lab_fra.sh --offline`); `make up` does it first when the database container ended with an error.
  `tests/lab_fra_test.sh` (12 checks) runs against stand-ins for sqlplus and rman, `tests/labctl_fra_test.sh`
  (2 checks) against a stand-in for docker: online `docker exec -i` (docker exec has no `-T`, the first version
  used it and `make fra` failed with a running container), offline `compose run -T`. Both in `make test`. Not run
  against a real lab. Session decisions (reversible): purge of the archived logs after the baseline instead of an RMAN
  deletion policy (not verifiable without a lab); no background watcher during a session; only seclab db26 wired
- `scripts/entra_lab_setup.sh`: idempotent Entra lab setup (DB app with App Roles, client app, service principal,
  two users, group, role assignments) with `--dry-run`, `--delete` (needs `--yes`) and `--help`; unknown switch is an
  error, tenant guard against `ENTRA_TENANT_ID`, secrets only via 600 temp files, jq environment and stdin of `op`.
  `tests/entra_lab_setup_test.sh` (`make test`, 16 checks) runs against stand-ins for `az`/`op`; `make lint-shell` now
  covers `scripts/` and `tests/`. Not run against a real tenant. Session decision (reversible): location `scripts/`
  (host-side), not `common/scripts/` (container-side); group App Role assignment (P1) and Conditional Access stay out
  of the script
- `run_dbsat.sh` / `lib_assess.sh` `check_no_secrets` (PR-4 follow-up): after `collect` the collection JSON is checked
  for the values of the secret-like variables and the account password; a hit or a missing / empty file stops the run
  with exit 1 (file name only, never a value). `docs/dbsat.md`: image of seclab db26 corrected to
  `oracle-free-labs:latest`
- `make samples`: fetches the Oracle Sample Schemas at `SAMPLE_SCHEMAS_TAG ?= v23.3` (pin still to be confirmed) into
  `SAMPLE_SCHEMAS_HOST_DIR` (default `~/oradba-labs-data/samples/db-sample-schemas`), `DRY_RUN=1` prints the git calls.
  Not run (needs network)
- DBSAT on a lab (2026-12-16, decision Stefan): `make dbsat LAB=<lab> DB=<db19|db26> PDB=<pdb>` runs DBSAT collect and
  report against one PDB (`common/scripts/lab_dbsat.sh` on the host, `run_dbsat.sh` v1.4.1 with `lib_assess.sh`,
  `lib_java.sh`, `create_dbsat_user.sql`, `drop_dbsat_user.sql`, `gather_missing_stats.sql` and `provide_jre.sh`
  ported from oracle-free-labs v1.8.0). The DBSAT zip stays outside the repo in `<lab>/shared/dbsat/`, a JRE 21
  comes from the `eclipse-temurin:21-jre` image into `<lab>/shared/tools/jre21`, the collector account has a random
  password per run and is dropped afterwards. Without `/usr/bin/perl` (seclab db26) the run warns at the start and at
  the end that only the database rules ran. Verified on seclab db19 and db26, see `docs/dbsat.md`
- `docs/entra-oauth.md`: client DN match needs both `TLS_SERVER_DN_MATCH` (thin) and `SSL_SERVER_DN_MATCH` (OCI/thick,
  ORA-25704 otherwise), found 2026-12-16
- Sample-schema strategy, framework part (2026-12-14): `docs/adr/0001-sample-schemas.md` and decision E15 in
  `docs/architecture.md` (Oracle Sample Schemas HR / CO / SH as the standard, SCOTT only for quick tests, own data
  only as overlay `HR_SEC`, `TVD_HR` phased out, pinned tag). `common/scripts/create_hr.sql` installs HR from a
  local checkout (pin `SAMPLE_SCHEMAS_TAG` still to be confirmed, installer arguments TBD); `create_hr_sec.sql`
  is the overlay skeleton (synthetic sensitive columns, tenant column, roles and demo accounts). Not yet tested
  against a database, not yet wired into the labs
- `docs/evidence/pqc-19-33/` (2026-12-09): PQC lab run on 19.33 EE (RU 19.33.0.0.261020, dbca in a throwaway
  container) and 26ai Free 23.26.4 - `crypto_provider.py` switch (library swap, restart needed), negotiated TLS 1.3
  groups per `TLS_KEY_EXCHANGE_GROUPS` from handshake captures (default and `hybrid` X25519MLKEM768, `ml-kem`
  MLKEM512), legacy client against a next-gen server (ECDHE; with `hybrid` RSA key transport), ezTLS (works with
  the legacy provider, EC groups only on TCP, `EZTLS=TRUE` and `ON` both accepted), TDE / RMAN / Data Pump AES128
  defaults. Scripts: `tls_probe.sh`, `run_variants.sh`, `tls_groups.py` (pcap decoder, standard library only).
  Session decisions (reversible): openssl cross-check from the 26ai container instead of the Mac (no host ports),
  pcap of the NNE comparison not kept (O5LOGON exchange)
- `docs/evidence/pqc-19-33/` follow-up run (2026-12-10): `TLS_KEY_EXCHANGE_GROUPS` in `listener.ora` governs the
  first (listener) handshake; single group names (`MLKEM1024`, `SecP384r1MLKEM1024`) are rejected with ORA-12560, no
  documented value reaches ML-KEM-1024; connect-string `SECURITY` form works; 26ai TLS 1.2 client against `hybrid`
  gets DHE (19.33: RSA key transport); 26ai TDE default AES256 XTS (parameter without underscore, AES192 only CFB),
  RMAN default AES256 CFB, Data Pump encryption not available on Free; 19.33 next-gen client against legacy server:
  TLS 1.2 ECDHE, `hybrid` or `TLS_VERSION=1.3` on the client fail. `tls_probe.sh -L` (listener.ora parameters),
  `03_tde_defaults.sh` runs on 26ai too, `01_create_db.sh` documents the `--init` requirement
- `.gitleaks.toml`: default rules plus a narrow allowlist for TLS group names (`TLS_KEY_EXCHANGE_GROUPS=MLKEM1024`
  matched generic-api-key); a real-looking key in the same file is still reported (Session-Entscheid, umkehrbar)
- `tasks/plan-oradba-docker.md` (2026-12-02): plan for the image repo oradba-docker (labs-M1) - analysis,
  decisions (EE/SE2 only, home via AutoUpgrade, Oracle container interface, lifecycle building blocks in oradba,
  19c on OL8), phase 1 result (19c ARM home green on OL8, red on OL9) and 13 odb_autoupgrade findings; first image
  `oradba/database:19.33-ee` (arm64) green in github.com/oehrlis/oradba-docker
- audit26: app simulator from `ora-db-audit-eng/lab/app` as lab services (2026-12-01) - `labs/audit26/app/`,
  services `app-classic` (TVD_HR, fixed `172.28.0.21`), `app-paas` (SCOTT, replicas), `app-k8s-1..3` (pod-style
  hostnames), opt-in with `COMPOSE_PROFILES=app` in `lab.env` (decision Stefan). Lab network `172.28.0.0/24`, DB at
  `172.28.0.10`, so the `IP_ADDRESS` / `HOST` conditions of ora-db-audit-eng work unchanged. `simulate.py` reads
  valid TVD_HR job and department keys at runtime (the lab TVD_HR data differs; fixed keys failed with ORA-02291).
  Tested against forensics/FXPDB1: classic and k8s-1 containers, logins, DML, failed logins (1017) and refused DDL
  (1031) in the audit trail with the expected hosts; compose config with and without the profile. The off-path
  demo stays with ora-db-audit-eng
- audit26: application accounts for the app simulator (2026-12-01) - setup hook `17_create_app_users_auditpdb1.sh`
  with `common/scripts/create_app_users.sql`: `TVD_HR_APPUSER`, `SCOTT_APPUSER`, `TVD_HR_APPBATCH`,
  `SCOTT_APPBATCH`, roles `R_DB_CONN` and `R_<SCHEMA>_RD/_RW/_BATCH` (grants on all tables, views, sequences),
  profile `P_LAB_APP` (no lockout, also for the schema owners), password `LAB_APP_PWD` in `lab.env`. Rerunnable,
  also while the simulator is connected (accounts are altered, never dropped - DROP failed with ORA-01940).
  Tested on forensics/FXPDB1: two runs, listener logins, DML allowed, DDL refused. In audit26 with the next rebuild.
  Classification of the old steps 20-35: `tasks/plan-audit26-migration.md`
- `docs/entra-oauth.md`: Oracle Database logon with Microsoft Entra ID OAuth2 tokens (19c/26ai) - prerequisites,
  Entra setup, client matrix, limits, comparison with Kerberos + CMU, test-tenant guide, lab result. Moved from
  oci-labs `docs/runbook-entra-oauth.md` on 2026-12-01 (the lab lives here)
- `docs/evidence/entra-oauth-2026-12/`: measurements on seclab db26 - audit identity (Entra object ID, app client
  ID for service principals), shared-schema session limit, proxy (`TOKEN_GLOBAL_PROXY`), scheduler, connected-user
  DB link (fails), TCPS certificate across recreate
- `docs/evidence/entra-oauth-2026-12/raw/entra-setup-oneoff.sh` (sanitized one-off Entra setup) and
  `tasks/plan-entra-setup-script.md` (brief for the idempotent setup script)
- Entra evidence row 17: an open token session outlives the token (50 min past expiry, new query ok) -
  `raw/token-expiry-heartbeat.txt` (`.txt`, because `*.log` is git-ignored)
- Entra evidence rows 18-22 (2026-12-01): leaver - disabled principal keeps open sessions and can still log on
  with an issued token; parameters in CDB$ROOT are not inherited by the PDB; ID token rejected (ORA-01017); Data
  Pump with token works; SQL Developer Desktop inconclusive (JDBC route ORA-18726, thick route to test); row 16 corrected
  (only the SQL*Plus test proves macOS OCI)
- Entra evidence row 22 measured (2026-12-01): SQL Developer Desktop 26.2 on macOS works with the thick driver
  (`jdbcoci` 23.26.2, browser login, `TOKEN_GLOBAL`); macOS prerequisites documented (`jspawnhelper` exec bit,
  `java.library.path` in `product.conf`, `TNS_ADMIN`); client matrix and backlog updated, Toad task now macOS or Windows
- Entra evidence rows 23-24 (2026-12-01): Toad for Oracle 2026 R2 on macOS (Wine, Windows Instant Client 23.7)
  works with an `OAUTH` token file, `AZURE_INTERACTIVE` fails (ORA-25722); device-code flow blocked by Security
  Defaults (AADSTS530035). `raw/entra-pkce-token.py`: sanitized browser login that writes the token file
- Entra evidence rows 25-28 (2026-12-01): SQL Developer for VS Code 26.3.1 works via TNS alias (no Entra option in
  the dialog, `sdk install jdbc-azure` in the extension SQLcl); disabled user keeps open sessions and new logons
  with an issued token; key cache survives an Entra outage but not a PDB restart (keys from `login.windows.net`);
  19c (19.27) token logon works over TCPS, ORA-25700 without TLS. Runbook assumptions and backlog reduced
- `docs/evidence/free-23-26-4/06-build-origin.md`: build origin of the Free 23.26.4 image (2026-12-01). The
  registry images are not built 1:1 from `main` of oracle/docker-images; the prebuilt scripts are byte-identical to
  the open, unreviewed PR #3144, which also deletes the DBCA templates; the strict startup hooks are in no public
  source. Control flow with line numbers, issue search (no duplicate, related #2590 / #2644), repro of the commands
  sent to Oracle (23.26.4: no `SETUP-RAN` after 31 s, 23.26.3: `SETUP-RAN` after 107 s), where an issue or fix
  goes. README: claim 6, claim 2b documented upstream, claim 5 refined; `mail-draft.md`: answers and follow-up
- `docs/evidence/free-23-26-4/issue-draft.md`: draft issue for oracle/docker-images (empty bind mount gets the
  prebuilt database, setup scripts never run; silent stop on a failing startup script), posted 2026-12-01 as oracle/docker-images#3161
- seclab db26: optional TCPS and Microsoft Entra ID token logon. `common/scripts/enable_tcps.sh` (startup hook
  `05_enable_tcps.sh`, `LAB_TCPS=true`) calls the image's `configTcps.sh` once and keeps the certificate across
  restarts; host port `DB26_TCPS_PORT` (1578). `common/scripts/configure_entra_id.sh` with `configure_entra_id.sql`
  / `remove_entra_id.sql` (setup hook `30_configure_entra_id_labpdb1.sh`, `ENTRA_*` in `lab.env`): identity
  provider parameters, `LUKE` exclusive, `EMPIRE` shared, role `EMPIRE_READ`, LOGON policy with paired NOAUDIT.
  Tested 2026-11-30 on seclab-db26 23.26.3 by hand: TCPS handshake, configure, rerun, remove, reconfigure.
  After recreating db26 (`make up LAB=seclab`, db19 untouched): TLS on 127.0.0.1:1578 from the host, `CN=localhost`,
  SHA256 fingerprint equal to the client wallet certificate, hook logged "certificate kept", Entra config in LABPDB1
  intact
- `docs/setup-contract.md`: TCPS requirement for oradba-docker - keep wallet and certificate across starts
  (`configTcps.sh` rebuilds both on every call; finding from the seclab TCPS work)
- `docs/setup-contract.md`: what a base image must deliver (data directory, empty vs existing data, `setup/` once
  after create, `startup/` on every start, environment, character set), images against it (Free 23.26.3 and EE
  fulfil it, Free 23.26.4 does not) and oradba-docker on paper. Decision 2026-11-30: the labs stay on the
  documented `setup/` + `startup/` path
- Labs `dict26` and `dict19`: single-use dictionary labs for `aitk oracle-check`. `make snapshot LAB=...` runs up,
  dictionary export of root and PDB, parse smoke test, purge (EXIT trap, also on failure) and seven cleanup checks;
  `lab-meta.json` with version, RU, behind flag and measured resources. Target levels in
  `common/config/target-levels.env`. dict19 creates `PDB1` with a setup hook and the snapshot waits for an open PDB
- `common/scripts/dict_snapshot.sh` / `.py`, `common/sql/dict_snapshot.sql`; `lab_verify.sh` profile `snapshot`
  (requires NOARCHIVELOG, skips baseline checks)
- Lab `forensics19`: throwaway 19c counterpart of `forensics` (19c EE `trivadis/ora_db:19.27.0.0`, CDB `FX19` +
  `FXPDB1`, port 1577) for the delphi-oradba verification of the legacy forensics capture on 19c
- Lab `forensics`: throwaway lab for Oracle forensics and data-recovery recipes (delphi-oradba
  `topics/forensics/recipes/`) on top of `base26` (26ai Free 23.26.3, CDB `FREE` + `FXPDB1`, port 1576),
  archivelog, minimal supplemental logging, small tablespace `FX_DATA`. May be destroyed and rebuilt at will;
  ships no scenario data - recipes create their evidence at runtime
- `docs/evidence/free-23-26-4/`: evidence for the Oracle Free 23.26.4.0 image (size, missing DBCA template,
  `startPrebuilt.sh`, character set, documentation) against 23.26.3.0, pinned by digest; `collect.sh` reproduces
  it in three phases (registry, static, runtime). Runtime results t1-t6 (arm64) and `mail-draft.md` (documentation
  feedback plus the two create-path defects: DBT-10508, non-default `ORACLE_SID`)

### Changed

- `docs/setup-contract.md`: the rule "never `SHUTDOWN` in an interactive session" gets a named, not yet measured
  exception for `tde26` (planned restart for the static `WALLET_ROOT`, measured only on seclab). The reset-by-copy
  mechanism is documented there too. `labs/tde26/setup/db26/15_create_lab_users_tdepdb1.sh` is executable like the
  other labs' scripts
- `COMPOSE` now reaches every container call: `make probe` (`docker ps` at parse time), `make lint-compose`,
  `lab_dbsat.sh` and `provide_jre.sh` were hard-wired to `docker`. Default stays docker, behaviour unchanged;
  a test (`tests/lab_runtime_check_test.sh`) fails on a new hard-wired `docker` command in `common/scripts` or
  the Makefile. Only checked with stand-ins
- base19 runs on the own image `oradba/database:19.33-ee` (oradba-docker, labs-M2) instead of
  `trivadis/ora_db:19.27.0.0`: Oracle container contract (data `/opt/oracle/oradata`, hooks
  `/opt/oracle/scripts/{setup,startup}`), `ORACLE_PDB=LABPDB1` on create, `ENABLE_ARCHIVELOG=true`, image
  healthcheck without override, `stop_grace_period: 2m`, memory 4g. Lab run 2026-12-11/13 (arm64): `make up`
  (create about 18 min), `verify`, `reset`, restart on existing data (34 s) - all green
- `labctl.sh` 0.3.2: db19 with the Oracle layout (`DB19_ORADATA`, marker `.<SID>.created`) next to the
  trivadis layout (`DB19_DATA`, still used by dict19, forensics19, seclab)
- base19 verify no longer expects `HR`: it came from the seed of the trivadis image, the lab hooks never created
  it (same as base26). Session decision (reversible)
- `docs/setup-contract.md`: oradba-docker measured against the contract (row in the image table, section with
  create, hooks, healthcheck, image change; TCPS still open)
- Sprint KW49, goal 1 "one setup for all base images" closed (2026-12-01): labs stay on the documented image path
  (`setup/` + `startup/`, contract `docs/setup-contract.md`) on Free 23.26.3.0 and the official EE images. Green:
  base26, dv26, dict26, forensics on Free 23.26.3.0; base26 on `enterprise:19.19.0.0` except Unified Auditing
  pure mode (19c mixed mode, image). Image switch = `DB26_IMAGE` / `DB26_VERSION` in `lab.env.example` plus the
  documented healthcheck override. Cut on purpose (backlog): `enterprise_ru:23.26.4.0` and `19.33.0.0` (amd64
  only). Free 23.26.4.0 not used (setup never runs), reported as oracle/docker-images#3161

- dict26 and forensics aligned with base26 (2026-12-01): healthcheck override in both compose files (no sqlplus
  probe while DBCA runs, ORA-12721); forensics on plain Free 23.26.3.0 instead of `oracle-free-labs`, setup hook
  `01_drop_pdb_freepdb1.sql` -> `01_drop_default_pdbs.sql`. dict26 keeps `FREEPDB1` (snapshot target). Tested:
  `make snapshot LAB=dict26` green with all cleanup checks (2:32), `make up LAB=forensics` green incl. verify (2:28,
  only `PDB$SEED` and `FXPDB1`), then `make down LAB=forensics PURGE=1`
- base26, dv26, audit26: `01_drop_pdb_freepdb1.sql` -> `01_drop_default_pdbs.sql`, drops `FREEPDB1` (Free) and
  `ORCLPDB1` (EE) if present. Tested on the official EE image `enterprise:19.19.0.0` (arm64): base26 green except
  Unified Auditing pure mode (19c mixed mode, an image matter)
- base26, dv26, audit26: `lab.env.example` defaults to the plain Oracle image
  `container-registry.oracle.com/database/free:23.26.3.0` instead of `oracle-free-labs:latest` (being replaced);
  base26 verify expects `LABPDB1:SCOTT,TVD_HR`
- `docs/evidence/free-23-26-4/mail-draft.md`: short version, sent 2026-11-30
- `make lint-shell` also checks scripts under `docs/`; `.work/` (throwaway work directories) is gitignored

### Fixed

- `scripts/lab_runtime_check.sh` 0.1.1: the compose field for podman showed the provider banner instead of the
  version - podman 6.2 wraps the banner in ANSI codes, so the `^>>>>` filter missed it; the codes are stripped
  first (test stand-in now emits the real podman 6 output). Usage and `docs/runtime-check.md`: Colima can be
  selected per run with `DOCKER_CONTEXT=colima`, and `colima start` switches the global docker context on its own
  (found in the first real run 2026-12-30, which also replaces the "stand-ins only" status).
- seclab db19: SGA floor 1536M (startup hook `06_sga_target.sql`) against ORA-04031 in parallel test runs
  (closes #2). Session decision (reversible): fixed value in the hook, not a `lab.env` variable; applies at the
  next restart, no rebuild
- seclab db26: startup hook `06_component_versions.sh` reports registry components that differ from the binary
  and runs `datapatch -verbose` by default (`LAB_DATAPATCH=true`; `warn` only reports); `make verify` fails on
  such a mismatch on 26ai (closes #3). Decision Stefan 2026-12-17: patch default on, every start repairs itself.
  Root cause (new binary under an old dictionary) belongs to the image (task in `oradba-docker`); the hook stays
  as a safeguard
- `lab_verify.sh`: a database container without a published port 1521 ended verify with exit 1 and no output -
  `docker port` exits non-zero without a mapping and `pipefail` ended the assignment. Now a FAIL line with the
  container name, the other checks still run, the connect strings show `<not published>`. Reproduced 2026-12-14
  with a Free container without `ports:` (old: rc 1, 0 lines; new: rc 1, FAIL with name, RESULT line)
- Healthcheck reported an archiver stuck instance as healthy: the image probes read only `v$database.open_mode`.
  New `common/scripts/lab_health.sh` (healthcheck of base19, base26, dv26, audit26, forensics, seclab db26): no
  session while `dbca` runs, the image probe, then instance SUSPENDED, archiver STOPPED/FAILED, local archive
  destination in ERROR, recovery area full - unhealthy with the reason in the health log; a probe that hangs for
  20 s is unhealthy too. `lab_verify.sh` reports the same (instance, archiver). Measured on base26: recovery area
  below its usage -> unhealthy, restored -> healthy. The trivadis-based labs (seclab db19, dict19, forensics19)
  keep the image healthcheck until the M2 switch; dict26 has no `common/scripts` mount and keeps its inline check
- Version strings: `labctl.sh` printed 0.3.1, the headers of the Makefile and `create_lab_baseline.sh` said 0.2.0,
  the release is v0.3.0. `VERSION` is now the only source: `labctl.sh` reads it at runtime, the headers of the lab
  tooling (`Makefile`, `labctl.sh`, `lab_verify.sh`, `lab_health.sh`, `create_lab_baseline.sh`) carry the same
  value - `make version-sync` writes it, `make version-check` (part of `make lint`) fails on drift. Session decision
  (reversible): header = release version for these five files, other scripts keep their own revision
- `labctl.sh` 0.3.1 and `lab_verify.sh` 0.2.3: only the database services (`db19`, `db26`) count as lab
  containers. With the audit26 app simulator (`COMPOSE_PROFILES=app`) `make up` waited for the five app
  containers, which have no healthcheck, and failed after `START_TIMEOUT` with the recovery-area hint; verify
  stopped silently on the first app container (no listener port), and `make connect` without `DB=` picked
  `audit26-app-classic`. Measured 2026-12-03 on a fresh audit26 (Free 23.26.3): `make up` and verify green with
  the profile, the app accounts write DML and the expected failed logins (ORA-1017) into the trail
- seclab README: Entra ID link points to `docs/entra-oauth.md` (moved from oci-labs on 2026-12-01)
- base26, dv26, audit26: random first-start failure on Free 23.26.3 ("Database configuration failed", ORA-12721 in
  DBCA "Altering charactersets") - the image healthcheck opened a sqlplus session while DBCA ran (Docker probes
  every ~5 s in the start period). Healthcheck override in `compose.yml` skips the probe while `dbca` runs; it
  calls the image's own probe (EE: lock-aware `checkDBLockStatus.sh`, Free: `checkDBStatus.sh`), so the same
  compose file runs on both
- `labctl.sh`, `lab_verify.sh`: local SYSDBA login on images that do not export `ORACLE_SID` (official EE images) -
  the SID comes from `ora_pmon_<SID>` if unset
- CSPU level is read from the patch build date in `DBA_REGISTRY_SQLPATCH`, not the apply date (a fresh lab applies
  its RU today and looked current)

### Removed

- `tasks/plan-setup-mechanism.md`: sprint KW49 plan done, decision and result in `tasks/open-work.md`, this
  CHANGELOG and `tasks/state-2026-12-01.md` (last content: `68c46d9`)
- `tasks/state-2026-11-30.md`: superseded by `tasks/state-2026-12-01.md`, all open items done or in
  `tasks/open-work.md` (last content: `70f1115`)
- `tasks/state-2026-12-01.md`: superseded by `tasks/state-2026-12-03.md`, image repo task done (labs-M1), the
  Oracle-EE run is in `tasks/open-work.md` (last content: `0f387f2`)

- `tasks/state-2026-11-23-wait.md` and `tasks/state-2026-11-25-free.md`: superseded by
  `tasks/state-2026-11-30.md`, open items carried into it and `tasks/open-work.md` (last content: `4776ba2`,
  `ea3c2d1`)

## [0.3.0] - 2026-11-24

### Added

- Lab `dv26` and demo `database-vault`: throwaway Database Vault test lab (26ai Free, CDB `FREE` + `DVPDB1`, port
  1574) with the common accounts `C##DV_OWNER` / `C##DV_ACCTMGR`; DV is not configured, `LAB_BASELINE` is the pre-DV
  state. The demo configures and enables DV in root (CDB restart) and PDB, tests role realms (regular vs mandatory),
  `LAB_ADMIN` with `GRANT ANY ROLE`, `DV_PATCH_ADMIN` for `SYS` and its audit. New `common/scripts/create_dv_users.sql`.
  Tested 2026-11-24: full run, `make reset LAB=dv26` brings DV back to "not configured", `make down PURGE=1`
- `make reset` deletes the archived logs of every orphaned incarnation after the flashback (RMAN),
  keeping those of the `LAB_BASELINE` incarnation and the current one. Tested 2026-11-23 with two resets
  in a row on seclab (db19 54 % -> 36 %, db26 65 % -> 18 %) and on base19; the second flashback works
- `make verify` reports the recovery area usage per database and warns from 80 %. Every `make reset`
  (flashback + RESETLOGS) starts a new incarnation; the archived logs of the old ones stay in the
  recovery area (no backups, nothing reclaimable). seclab-db19 reached 100 % of its 6400M after nine
  days and 21 resets and stopped at startup with ORA-19809 / ORA-16038 (2026-11-22)
- `make up` names per database whether the image starts existing data or creates the database
  (same test as the image: `oradata/<SID>/` for `trivadis/ora_db`, `oradata/.<SID>.created` for Free;
  a running dbca - `make up` again during the first start - counts as creating)
- Lab `audit26`: Unified Auditing lab on top of `base26` (26ai Free, CDB `FREE` + `AUDITPDB1`, port 1573) with
  `SCOTT`, `TVD_HR`, `LAB_ADMIN`, `LAB_USER` and no lab-owned audit policies - demos bring their own and measure
  from a start timestamp. Database part of the M3 migration of `ora-db-audit-eng/lab`, pulled forward; the
  application simulator and the remaining setup steps stay in M3
- `base19` / `base26`: sample schemas `SCOTT` and `TVD_HR` in `LABPDB1` (setup hooks `16_create_scott_labpdb1.sql`,
  `17_create_tvd_hr_labpdb1.sql`, common scripts as in `audit26`); `base19` keeps the 19c template `HR`. Only a
  new database gets them - `make rebuild LAB=<lab>`. Tested 2026-11-23: base19 rebuild (dbca about 15 min), verify
  with `SCOTT`, `TVD_HR`, `HR` OK; base26 follows after the MFA demo (verify expects them only then)

### Changed

- `make up` / `make reset` abort on a failed start instead of waiting up to `READY_TIMEOUT` (3600 s):
  with the container name, the last 20 lines of the alert log (read in the container - the image tails
  it to `docker logs` only once its start script is done) and a pointer to `make verify` /
  `v$recovery_area_usage`. Abort when the image reports `WAS NOT SUCCESSFUL` (both images, also a failed
  dbca), and for existing data when the container is `unhealthy` or not healthy after `START_TIMEOUT`
  (default 300 s = image StartPeriod; a start takes 11-61 s). A database being created waits up to
  `READY_TIMEOUT`: during the 19c dbca (about 15 min) the container is `unhealthy` from about 8 min
  (StartPeriod 300 s, 3 x 60 s checks). Tested 2026-11-23 on base26 with a provoked ORA-16038 (recovery
  area below its usage, archiver stuck, container killed): abort after 11 s with ORA-16038 / ORA-19809
  in the tail

- Demo READMEs `verifier`, `unified-audit`, `tde`: timings of the full rerun on 2026-11-22

### Fixed

- `init_audit_config.sql`: the daily unified audit archive timestamp job uses
  `SYS_EXTRACT_UTC(SYSTIMESTAMP) - INTERVAL` instead of `sysdate - N`. `SET_LAST_ARCHIVE_TIMESTAMP` expects UTC;
  on a UTC+1 server the boundary was off by one hour (lab-verified 2026-11-24). Not run against a lab
- `labctl.sh`: `DRY_RUN` accepted only `TRUE`; any other spelling (`DRY_RUN=1` called directly) ran
  live. Now `TRUE|1|yes` / `FALSE|0|no` (case-insensitive), anything else is an error

- `demos/tde`: `reset.sql` claimed that `make reset` clears the remaining master key metadata. Tested
  2026-11-22 on 23.26.3: `V$DATABASE_KEY_INFO.MASTERKEY_ACTIVATED` stays `YES` after the flashback
  (control file); only `make rebuild LAB=seclab` returns to a database without keys. README updated

- seclab db19: Java pool floor `java_pool_size = 64M` (spfile, new startup hook
  `labs/seclab/startup/db19/05_java_pool.sql`). With the image default (16M under ASMM) repeated privesc
  weak/reset cycles filled the pool and `stage.sh unweak` (m4b, `DBMS_JAVA`) failed with ORA-04031; online
  growth is refused with ORA-04033, so it takes effect at the next restart. Set on the running lab 2026-11-16

### Removed

- `tasks/state-2026-11-13.md` (last content `575c8f8`) and `tasks/state-2026-11-23.md` (last content `14141c7`):
  superseded park states, every open item carried over to `tasks/open-work.md` or done; the current park is
  `tasks/state-2026-11-23-wait.md`. Read them with `git show <commit>:<path>`
- `tasks/open-work.md`: completed sections (v0.2.0 mechanics, test session 2026-11-22, audit26 build) - their
  results are in this CHANGELOG and `docs/architecture.md`

## [0.2.0] - 2026-11-13

### Changed

- Mechanics follow oracle-free-labs and the Oracle container contract (decisions E8-E11 in
  `docs/architecture.md`): data under `/opt/oracle/oradata` (19c `trivadis/ora_db` mapped to
  `/u01` + `INSTANCE_INIT`), configuration only through the image's `setup/` and `startup/`
  hooks, the image's own healthcheck
- Storage per lab in `lab.env`: `LAB_STORAGE=bind` (`LAB_DATA_BASE/<lab>/<db>`); the data path
  carries no image version. `volume` is rejected with a message for now (nocopy volume owned by
  root, without nocopy the prebuilt Free DB skips the setup hooks) - planned with M5
- Hooks and shared scripts taken 1:1 from oracle-free-labs `labdb` and `config/common/scripts`,
  mounted at the same path `/opt/oracle/common/scripts`; `common/sql/` merged into
  `common/scripts/`
- Standard PDB `LABPDB1` with the `labdb` core configuration in all labs (E14); `base26` is the
  `labdb` (image `oracle-free-labs:latest`); `seclab` adds `DEMOPDB`
- `LAB_BASELINE` is created by the last startup hook; `make up` waits for healthy + baseline
- An existing `lab.env` is completed with new keys from `lab.env.example`, existing values are
  never changed (named in the output)
- `verify.sh` reads ports, PDBs and services from the running containers

### Added

- `make rebuild LAB=<name>` (data gone, databases created again), `COMPOSE=` selector
- `common/scripts/feature_probe.sh` / `make probe`: feature traces per release in home and
  dictionary, `--diff` and `--list` between two releases (image mode needs no database)
- `docs/architecture.md`: start here, process overview, repository boundaries, decisions E8-E14
- Demos `demos/verifier`, `demos/unified-audit`, `demos/tde` (`requires: seclab`), mounted
  read-only at `/opt/oracle/demos` in seclab

### Removed

- `common_db_config.sql`: legacy common profiles, password verify function and common users
  (project-specific names from oracle-free-labs, not needed by any lab)
- Own setup layer of 0.1.0: `labctl` running setup hooks, marker files `.oradba-labs.setup` and
  `/tmp/oradba-labs.ready`, own healthcheck, `oradba.labs.*` compose labels, `lab_sql.sh`,
  `lab_ready.sh`, `create_pdb.sh`, `enable_unified_audit.sh` - all of it worked around named
  volumes being pre-filled by the Free image's prebuilt database (see `tasks/lessons.md`);
  last content in `v0.1.0`
- Docker named volumes as the only storage

## [0.1.0] - 2026-11-13

### Added

- Repository skeleton (M0 of the lab architecture): README, CLAUDE.md, LICENSE (Apache 2.0),
  `.gitignore`, `.markdownlint.json`, VERSION, Makefile
- `make list | up | down | reset | status | connect | verify LAB=<name>` on top of
  `common/scripts/labctl.sh`; `down` keeps data volumes unless `PURGE=1`
- `make up` waits for healthy + ready marker, runs pending setup hooks, creates the guaranteed
  restore point `LAB_BASELINE`; `make reset` flashes all lab databases back to it in parallel
- `lab.env` generated from `lab.env.example` with random passwords at the first `make up`
- Generic `lab_verify.sh`: health, ARCHIVELOG, Unified Auditing, restore point, listener login
  per PDB, expected accounts, connect strings - driven by `oradba.labs.*` compose labels
- Labs `base19` (`trivadis/ora_db:19.27.0.0`, CDB + PDB1), `base26` (26ai Free 23.26.3,
  FREEPDB1) and `seclab` (both side by side, `DEMOPDB` with SCOTT, TVD_HR, LAB_ADMIN, LAB_USER),
  all with Unified Auditing pure mode
- `common/sql/` with SCOTT, TVD_HR (trimmed: no passwords, no VPD part), PDB and lab-account
  scripts; `catalogue.md`; `demos/README.md` with the demo convention (`requires: <lab>`)
- `make lint`, `make check` (shellcheck, markdownlint, compose config, gitleaks), `make tag`
