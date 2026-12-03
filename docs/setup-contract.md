# Setup contract - what a base image must deliver

A lab in this repository runs on any base image that fulfils this contract: Oracle Free, the official Enterprise
Edition images and, from the next milestone, the own `oradba-docker` images. Switching the image is one line in
`labs/<lab>/lab.env` (`DB26_IMAGE` / `DB26_VERSION`). The contract is the Oracle container pattern as the image
pages document it (decision E8 in `architecture.md`): the image creates the database, the lab customizes it
through the `setup/` and `startup/` hooks.

Sources: the image pages on [container-registry.oracle.com](https://container-registry.oracle.com) (Database ->
`free`, `enterprise`, `enterprise_ru`), the `SingleInstance` scripts in
[oracle/docker-images](https://github.com/oracle/docker-images/tree/main/OracleDatabase/SingleInstance), and the
measurements in `evidence/free-23-26-4/`.

## What the image must deliver

<!-- markdownlint-disable MD013 MD060 -->
| # | Item | Requirement |
| --- | --- | --- |
| 1 | Data directory | Database files under `/opt/oracle/oradata`, owned by UID 54321, works as a bind mount of an empty host directory |
| 2 | Empty data directory | The image **creates a new database** (DBCA or equivalent) and then runs every `*.sql` / `*.sh` in `/opt/oracle/scripts/setup` once, in sort order, as `oracle` |
| 3 | Existing data directory | The image starts the database in it, never creates or overwrites one, and does not run `setup/` |
| 4 | Startup hooks | Every `*.sql` / `*.sh` in `/opt/oracle/scripts/startup` runs on every start, also the first one (after `setup/`), after the database is open |
| 5 | Environment | `ORACLE_PWD` (SYS, SYSTEM, PDBADMIN); `ENABLE_ARCHIVELOG=true` applied on create; `ORACLE_SID` / `ORACLE_PDB` honoured on create where the lab sets them |
| 6 | Character set | `ORACLE_CHARACTERSET` applies to the new database (CDB); default AL32UTF8 |
| 7 | Healthcheck | The image's own healthcheck; `healthy` = database open |
| 8 | Configuration persistence | Files the image keeps outside `oradata` (wallet, network files) under `/opt/oracle/dbconfig/<SID>`; optional |
<!-- markdownlint-restore -->

Items 2 and 4 are the core: the lab's one-time configuration (PDB, users, schemas, audit) lives in
`labs/<lab>/setup/<db>/`, everything that has to happen on every start in `labs/<lab>/startup/<db>/`, the last
startup hook creates the restore point `LAB_BASELINE` once.

## What the lab scripts follow

- **Idempotent** - setup scripts check before they create (`create_pdb.sql` skips an existing PDB,
  `drop_pdb.sql` skips a missing one); startup hooks run on every start
- **Exit 0 on success, non-zero on a real error** - images differ in what they do with an error (Free 23.26.3
  logs it and continues, Free 23.26.4 stops the container); `labctl.sh` waits for `LAB_BASELINE` and aborts on
  `DATABASE SETUP WAS NOT SUCCESSFUL`
- **No SID hard-coded** - hooks get `ORACLE_SID` from the image; `labctl.sh` and `lab_verify.sh` take it from the
  environment or, if unset (EE images export it only inside their start script), from the `ora_pmon_<SID>` process
- **The image default PDB is removed by the lab** - `01_drop_default_pdbs.sql` drops `FREEPDB1` (Free) and
  `ORCLPDB1` (EE) if present; `ORACLE_PDB` is not set (Free 23.26.3 ignores it on create and then fails on
  `SAVE STATE` for it)
- **Unified Auditing pure mode** comes from the image - 26ai always; a 19c image must be linked with `uniaud_on`
  (the official 19c EE images are in mixed mode, the lab cannot change that without a relink)
- **Healthcheck override in every 26ai lab compose file** - the image probe (`checkDBStatus.sh`) opens a sqlplus
  session; Docker 25+ probes every ~5 s during the start period, and a session during the DBCA step "Altering
  charactersets" fails DBCA with ORA-12721 (container exits, "Database configuration failed"). The override keeps
  the image probe but reports unhealthy without connecting while `dbca` runs. Measured 2026-11-30: dv26 failed
  twice without it, base26 and dv26 green three times with it. It calls the image's own probe: the EE images
  already ship a lock-aware `checkDBLockStatus.sh` (no connect while `.<SID>.create_lck` is held) and get that one,
  Free gets `checkDBStatus.sh` - so the image switch stays one line. The image should do this itself (oradba-docker)
- Never `SHUTDOWN` in an interactive session on the Oracle images (the container stops); `make reset` does the
  flashback the supported way

## Images against the contract

Lab runs 2026-11-30 (arm64): Free 23.26.3 - base26 and dv26 green (rebuild, restart, reset); official EE
`enterprise:19.19.0.0` - base26 unchanged except image, version and memory (4g): `setup/`, `startup/`, ARCHIVELOG,
`LAB_BASELINE`, schemas, listener logins and `make reset` green, only "Unified Auditing pure mode" fails (19c
mixed mode, see above).

<!-- markdownlint-disable MD013 MD060 -->
| Image | 2 Empty dir: create + `setup/` | 4 `startup/` | 5 SID / PDB / ARCHIVELOG | 6 Character set | Status |
| --- | --- | --- | --- | --- | --- |
| `container-registry.oracle.com/database/free:23.26.3.0` | yes, DBCA from template (about 2 min arm64) | yes | SID `FREE`, PDB `FREEPDB1`; ARCHIVELOG yes | CDB | **fulfils** - default for the 26ai labs |
| `container-registry.oracle.com/database/free:23.26.4.0` | **no** - extracts a prebuilt database, `setup/` never runs; forcing the create path fails (DBT-10508) | yes, first error stops the container | SID only `FREE`; ARCHIVELOG of the prebuilt database | PDB only | **does not fulfil** - not used until oradba-docker (labs-M2) |
| `container-registry.oracle.com/database/enterprise_ru:<RU>`, `enterprise:<version>` | yes, DBCA (15+ min) | yes | SID default `ORCLCDB`, PDB default `ORCLPDB1`; ARCHIVELOG off unless set; healthcheck lock-aware | CDB | fulfils per documentation. Architectures (2026-11-30): `enterprise_ru:23.26.4.0` and `19.33.0.0` amd64 only, `enterprise:19.19.0.0` arm64 - lab runs are tracked in the repo working notes |
| `oracle-free-labs` (legacy, Free 23.26.3 + OraDBA) | as Free 23.26.3 | yes | as Free 23.26.3 | CDB | fulfils, being replaced by the plain Free image |
| `trivadis/ora_db` 19c (legacy) | yes, via `INSTANCE_INIT=/u01/config/setup` | via `/u01/config/startup` | data under `/u01` | CDB | mapped in the 19c lab compose files until M2 |
<!-- markdownlint-restore -->

Free 23.26.4 is documented in `evidence/free-23-26-4/`; the question to Oracle whether the prebuilt-only behaviour
is intended is open (`mail-draft.md`).

## oradba-docker against the contract (on paper)

`oradba-docker` does not exist yet (M1). What it has to deliver so that the labs run on it unchanged:

- items 1-8 as above, exactly the Oracle pattern: data in `/opt/oracle/oradata`, `setup/` once after create,
  `startup/` on every start
- a working create path for Free as well: an own DBCA template or a seed restore (E10), never only a prebuilt copy
  - otherwise it inherits the 23.26.4 gap
- `ORACLE_SID`, `ORACLE_PDB`, `ORACLE_CHARACTERSET` and `ENABLE_ARCHIVELOG` honoured on create, also for Free
- one documented behaviour for hook errors - recommended: stop the container and name the failing script in the
  log (Free 23.26.4 exits without a reason)
- a healthcheck that does not connect while the database is being created (see the override above)
- 19c: Unified Auditing pure mode linked in (`uniaud_on`)
- TCPS (`ENABLE_TCPS`): keep the wallet and certificate across starts - the Oracle `configTcps.sh` rebuilds both on
  every call, and 23.26.4 calls it on every start, so clients lose the trust each time (finding 2026-11-30 from
  the seclab TCPS work; seclab uses its own switch `LAB_TCPS` and calls it once)
- an image label with the database version (`org.opencontainers.image.version`)
