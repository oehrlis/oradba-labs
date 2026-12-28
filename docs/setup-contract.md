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
| 7 | Healthcheck | The image's own probe; `healthy` = database open. The labs add `common/scripts/lab_health.sh` on top (instance not suspended, archiver not stuck) |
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
- **`common/scripts/lab_health.sh` is that override** (2026-12-14, all labs on Oracle-contract images: base19,
  base26, dv26, audit26, forensics, seclab db26): no session while `dbca` runs, then the image probe, then what the
  Oracle probes do not read - `v$instance.database_status` (SUSPENDED), `v$instance.archiver` (STOPPED/FAILED), a
  local `v$archive_dest` in ERROR, a full recovery area. The probe runs with a 20 s timeout; a hang is unhealthy.
  The reason is in `docker inspect --format '{{json .State.Health}}'`. Measured on base26 (Free 23.26.3) with the
  recovery area set below its usage: archiver FAILED, dest ERROR ORA-19809, unhealthy after three probes, healthy
  again after the size was restored. The Free probe logs in without SYSDBA and fails there too (ORA-00257 lets
  only SYSDBA in); a probe that reads only `open_mode` as SYSDBA does not. The trivadis images (seclab db19,
  dict19, forensics19) keep their own healthcheck until the M2 switch
- **Recovery area under control** (seclab db26, 2026-12-27): a lab database has no backups, so archived logs are
  never reclaimable, and the guaranteed restore point `LAB_BASELINE` keeps flashback logs - the area fills until
  ORA-19809 / ORA-16038 and the instance no longer opens. Startup hook `80_recovery_area.sh` runs
  `common/scripts/lab_fra.sh` before the baseline hook: fixed `db_recovery_file_dest_size` (`LAB_FRA_SIZE`, default
  20G) and deletion of the archived logs generated after the restore point (`LAB_FRA_PURGE`). An already full area
  stops the instance before any startup hook runs; only the host side can repair that: `labctl.sh fra` /
  `make fra` (also run by `make up` after a container that ended with an error) starts a one-off container of the
  same image and mounts, `lab_fra.sh --offline` repairs and shuts down. No entrypoint of its own in the lab
  container - the one-off container is a host-side repair tool. Which state the container is in after ORA-19809 /
  ORA-16038 is not measured: on Free 23.26.3 a failed startup script leaves it running (unhealthy,
  `03-startup.md` t6), 23.26.4 ends it. Only an exited container triggers the repair in `make up`; a running,
  unhealthy one needs `make down LAB=<lab>` and then `make fra LAB=<lab>` (a running container takes the online
  path, which cannot open the database). Not yet run against a real full area.
  `make fra-check LAB=<lab>` (`common/scripts/lab_fra_check.sh`) checks this from the host, read only: container
  state (`docker inspect`), `v$recovery_file_dest` against `LAB_FRA_SIZE` of the container, `v$recovery_area_usage`,
  the hook messages in the container log, the spfile (where the offline repair looks) and `LAB_BASELINE`, PASS or
  FAIL per check. `SIMULATE_FULL=1` additionally sets the size to the usage and switches logs until the area is
  full - it asks first and always rolls back (size, `lab_fra.sh`). It never runs reset, rebuild, down or up; it
  names the command. `HOLD_FULL=1` (`--hold-full`) is the same without the rollback, for testing the repair at
  the start: the area stays full - the database may stop - until `make fra LAB=<lab>` clears it (database down or
  container exited: `make down`, `make fra`, `make up`). It always asks first (`--yes` skips), names the lab and the
  clean-up command, and rolls back anyway when the area did not fill. Any other value than 1 or 0 is refused.
  Tested against stand-ins only, not against a real lab.
- **Reset by copy of the data directory** (`LAB_RESET=copy` in `lab.env`, only `tde26`, 2026-12-28): TDE state lives
  in the controlfile, the spfile and wallet files below `dbconfig` - none of it is in the flashback set, so the lab
  has no restore point (`LAB_BASELINE=none`, NOARCHIVELOG). `make golden LAB=<lab>` stops the containers with
  `docker stop` (`stop_grace_period: 2m`), insists on `exited 0` and saves `oradata` and `dbconfig` with
  `common/scripts/lab_copy.sh` in a one-off container of the same image and mounts (as root, `cp -a` keeps the owner,
  copy directory `<LAB_DATA_BASE>/<lab>/golden/<db>` mounted at `/opt/oracle/golden`); `make reset` asks, stops the
  same way, empties both directories and copies back. The image is not involved: the start after a restore is the
  contract's item 3 (existing data directory, `setup/` does not run). Host-side tool like `make fra`, no entrypoint of
  its own in the lab container. Tested against stand-ins only (`tests/lab_copy_test.sh`, `tests/labctl_copy_test.sh`);
  the clean exit code of `docker stop` on the Free image and the copy time are not measured.
- Never `SHUTDOWN` in an interactive session on the Oracle images (the container stops); `make reset` does the
  flashback the supported way
  - **Named exception, not yet measured: `tde26`.** `WALLET_ROOT` is static, so the demo blocks 1, 2 and 4 run a
    planned `SHUTDOWN IMMEDIATE` / `STARTUP` from `labs/tde26/demo/tde_restart.sql` inside the session. This was
    measured only on seclab (23.26.3), not on the Free image. If the container stops on the first run, the fallback
    is `docker start` instead of the session restart; the sentence above is then adjusted to the result.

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
| `oradba/database:19.33-ee` (oradba-docker, built locally, arm64) | yes, own DBCA template without seed (`oradba_dbca.sh --template-type dbt`, about 20 min arm64) | yes, first error stops the container with script name and exit code | SID and PDB honoured; ARCHIVELOG with `ENABLE_ARCHIVELOG=true` | CDB | **fulfils** - base19 since 2026-12-11; datapatch on start after an RU change |
| `trivadis/ora_db` 19c (legacy) | yes, via `INSTANCE_INIT=/u01/config/setup` | via `/u01/config/startup` | data under `/u01` | CDB | mapped in the other 19c lab compose files (dict19, forensics19, seclab) |
<!-- markdownlint-restore -->

Free 23.26.4 is documented in `evidence/free-23-26-4/`; the question to Oracle whether the prebuilt-only behaviour
is intended is open (`mail-draft.md`).

## oradba-docker against the contract

`oradba-docker` builds `oradba/database:<RU>-ee` (19c EE, arm64 so far) with the Oracle interface; the work is
done by the OraDBA lifecycle scripts. Measured 2026-12-11 (`make test` / `make test-upgrade` in oradba-docker,
base19 here):

- items 1-8 as above: data in `/opt/oracle/oradata`, configuration files in `oradata/dbconfig/<SID>`, `setup/`
  once after create, `startup/` on every start, `ORACLE_SID` / `ORACLE_PDB` / `ORACLE_CHARACTERSET` /
  `ENABLE_ARCHIVELOG` honoured on create
- create path without a prebuilt copy: DBCA template without seed, components `security` (catalog, catproc,
  XDB, OWM, Label Security, Database Vault installed but not enabled) - all VALID
- hook errors: the first failing hook stops the container; the log names the script and its exit code and
  prints `DATABASE SETUP WAS NOT SUCCESSFUL!` (`HOOK_ERROR=continue` logs and goes on)
- healthcheck without connect while the database is being created or started (lock chain of the EE images) -
  the compose override is not needed
- 19c: Unified Auditing pure mode linked in (`uniaud_on`)
- image change: a higher RU on the same data runs `datapatch` on start (19.32 -> 19.33: healthy after 2 min);
  a lower RU is not possible (ORA-01804)
- `docker stop` needs a grace period (`stop_grace_period: 2m`) for `SHUTDOWN IMMEDIATE`
- TCPS (`ENABLE_TCPS=true`, oradba-docker after 0.1.0): `configTcps.sh` with the Oracle interface, but the wallet
  and certificate stay in `oradata/dbconfig/<SID>/.tls-wallet` across starts and the client wallet in
  `oradata/clientWallet/<SID>` keeps working - the Oracle script rebuilds both on every call, and 23.26.4 calls it
  on every start, so clients lose the trust each time (finding 2026-11-30 from the seclab TCPS work; seclab db26 on
  Free keeps its own switch `LAB_TCPS` and calls it once)
- open: 26ai and amd64 images, Free built by oradba-docker (the 23.26.4 create gap)
- an image label with the database version (`org.opencontainers.image.version`)
