# seclab - Default security lab, 19c EE + 26ai Free side by side

The default lab for Oracle Database security talks and trainings: the same starting point on
19c and 26ai, so a demo shows the difference between the releases in one go.

| Item | db19 | db26 |
| --- | --- | --- |
| Image (`lab.env`) | `trivadis/ora_db:19.27.0.0` | `oracle-free-labs:latest` (23.26.3) |
| CDB | `SECDB19` | `FREE` |
| PDBs | `LABPDB1`, `DEMOPDB` | `LABPDB1`, `DEMOPDB` |
| Port | `127.0.0.1:1562` | `127.0.0.1:1572` |
| Container | `seclab-db19` | `seclab-db26` |

Both databases:

- core configuration of `labdb` in `LABPDB1` (as base19 / base26)
- `DEMOPDB` with the sample schemas `SCOTT` and `TVD_HR` (schema-only, no login), audit
  tablespace, and the lab accounts `LAB_ADMIN` (DBA in the PDB, runs demo setup/reset) and
  `LAB_USER` (CREATE SESSION) - passwords in `lab.env`, generated at the first `make up`
- Unified Auditing pure mode; demos bring and remove their own policies (`AUDIT` always paired
  with `NOAUDIT`)
- ARCHIVELOG, guaranteed restore point `LAB_BASELINE`
- `demos/` of this repo mounted read-only at `/opt/oracle/demos`
- db19 only: Java pool floor `java_pool_size = 64M` in the spfile (startup hook `05_java_pool.sql`). The image's
  ASMM default gives the Java pool 16M; the privesc demo (m4b, `DBMS_JAVA` grants) filled it until
  `stage.sh unweak` failed with ORA-04031. Online growth is refused (ORA-04033), so the floor applies from the
  next restart - `make reset` restarts the instance
- db19 only: SGA floor `sga_target = sga_max_size = 1536M` in the spfile (startup hook `06_sga_target.sql`, only
  raises). The image default of 768M ran into ORA-04031 with parallel test suites (issue #2); 1536M fits the 3g
  container limit. Static parameter: applies from the next restart (`make reset`). Limit: one lab, not a load test
  platform - beyond about 4 parallel suites raise `DB19_MEM` and the floor together
- db26 only: startup hook `06_component_versions.sh` compares `DBA_REGISTRY` with the binary version (issue #3:
  JAVAVM 23.26.3 in a 23.26.4 home, ORA-29548 after an image change under existing data). With
  `LAB_DATAPATCH=true` (default) every start that finds a mismatch runs `datapatch -verbose` itself (minutes, changes
  the dictionary; no mismatch = no datapatch). `make reset` flashes back to the baseline dictionary, the next start
  patches again. Switch off with `LAB_DATAPATCH=warn` in `lab.env` (report only, then run datapatch by hand).
  `make verify` fails on a mismatch (26ai)
- db26 only: recovery area (ORA-19809 / ORA-16038). The guaranteed restore point keeps flashback logs and the lab has
  no backups, so archived logs never become reclaimable and the area filled up until the instance stopped at the
  start. Startup hook `80_recovery_area.sh` (`common/scripts/lab_fra.sh`) sets `db_recovery_file_dest_size` to
  `LAB_FRA_SIZE` (default 20G, raised to usage + 25 % if usage is already above it) and, with `LAB_FRA_PURGE=true`
  (default), deletes at every start the archived logs generated after `LAB_BASELINE` - flashback to the baseline
  needs none of them. The size must stay above the database size (flashback logs). `make fra LAB=seclab` does the
  same by hand; with the database down it starts the image in a one-off container, mounts the instance, repairs and
  shuts down - the way out of a full area, where no startup hook can run. `make up` does that itself when the
  database container ended with an error. A start that fails for another reason is repaired the same way and
  fails again, with the alert log tail

```bash
make up LAB=seclab            # first start: dbca for 19c, about 15 min
make verify LAB=seclab        # checks + connect strings
make connect LAB=seclab DB=db26
make reset LAB=seclab         # FLASHBACK DATABASE to LAB_BASELINE, both DBs in parallel
make down LAB=seclab          # PURGE=1 also removes the data
```

Demos name this lab (`requires: seclab`) - see [../../demos/README.md](../../demos/README.md).
The intentionally insecure assessment baseline of oracle-free-labs (scenarios S01-S11) comes
later as an option (`PROFILE=insecure`, M3). Memory: both containers need about 6 GB.

## Optional: TCPS and Microsoft Entra ID token logon (db26)

Off by default. Lab plan, client matrix and limits: [docs/entra-oauth.md](../../docs/entra-oauth.md).

- **TCPS** (`LAB_TCPS=true` in `lab.env`): the startup hook `05_enable_tcps.sh` calls the image's own
  `configTcps.sh` once - self-signed certificate `CN=localhost`, listener endpoint 2484, host port
  `DB26_TCPS_PORT` (default 1578). The wallet is kept under `oradata/dbconfig/FREE/.tls-wallet`; later starts keep
  the certificate, `enable_tcps.sh --force` rebuilds it. Client wallet with `tnsnames.ora`:
  `<LAB_DATA_BASE>/seclab/db26/oradata/clientWallet/FREE` - its `sqlnet.ora` uses `DIRECTORY = ./`, so run the
  client from that directory or point `WALLET_LOCATION` at it.
- **Entra ID** (`ENTRA_*` in `lab.env`, needs TCPS): the setup hook `30_configure_entra_id_labpdb1.sh` sets
  `IDENTITY_PROVIDER_TYPE` / `IDENTITY_PROVIDER_CONFIG` in `LABPDB1` and creates `LUKE` (exclusive,
  `AZURE_USER=<ENTRA_USER_EXCLUSIVE>`), `EMPIRE` (shared, App Role `DB_SHARED`), role `EMPIRE_READ` (App Role
  `DB_READ`) and the LOGON audit policy `ORADBA_ENTRA_LOGON`. Values come from your own test tenant - never a
  corporate tenant, never in the repository.
- Setup hooks run only when the database is created. On an existing lab, run them by hand:

```bash
docker exec seclab-db26 bash /opt/oracle/common/scripts/enable_tcps.sh            # needs LAB_TCPS=true in the container
docker exec seclab-db26 bash /opt/oracle/common/scripts/configure_entra_id.sh -p LABPDB1
docker exec seclab-db26 bash /opt/oracle/common/scripts/configure_entra_id.sh -p LABPDB1 --remove
```
