# DBSAT on a lab

Run the Oracle Database Security Assessment Tool (DBSAT) against one PDB of a running lab:

```bash
make dbsat LAB=seclab DB=db26 PDB=DEMOPDB
make dbsat LAB=seclab DB=db19 PDB=DEMOPDB MODE=all DBSAT_ARGS="-g -S SCOTT"
make dbsat LAB=seclab DB=db26 PDB=DEMOPDB DRY_RUN=1
```

The make target calls `common/scripts/lab_dbsat.sh` (host), which calls `common/scripts/run_dbsat.sh` in the container
`<lab>-<db>`. The scripts come from oracle-free-labs v1.8.0 (`run_dbsat.sh` v1.4.1, decision 2026-12-16).

## Prerequisites

- **DBSAT zip, outside the repository** (Oracle license terms): download from
  [Oracle](https://www.oracle.com/database/technologies/security/dbsat.html) and copy it to
  `<LAB_DATA_BASE>/<lab>/shared/dbsat/` (default `~/oradba-labs-data/seclab/shared/dbsat/`). That folder is
  `/opt/oracle/data/dbsat` in the containers. The newest `dbsat*.zip` is used, `DBSAT_ZIP=<file>` picks one.
  Supported: DBSAT 4.x and 26.x (read from the launcher in the zip; an unknown release stops the run).
- **Java for report and discover:** 17+ (4.x) or 21+ (26.x). The images ship JDK 11. `lab_dbsat.sh` copies a JRE 21
  from the local image `eclipse-temurin:21-jre` (`ASSESS_JRE_IMAGE` overrides it) into
  `<lab>/shared/tools/jre21` - once per lab, shared by db19 and db26. Without Java the collection still runs and
  `run_dbsat.sh` stops with exit 5.
- **perl for the OS rules:** the collector runs every OS and NET rule through `/usr/bin/perl` and still reports
  success without it. seclab db19 has perl, **seclab db26 (`oracle-free-labs:latest`, Oracle Free based) has none**:
  the run prints a `WARN` at the start and a `WARN: PARTIAL ASSESSMENT` at the end, and the report holds the database
  rules only. The collector adds one "No such file" line per skipped OS command - that noise is expected there.

## What it does

- Creates the account `DBSAT_USER` in the PDB with a **random password per run** (environment variable of the
  process, never on a command line), runs `collect` and `report` (`MODE=all` adds `discover`) and **drops the account
  again** (`lab_dbsat.sh --keep-user` keeps it, `--delete` removes account and output).
- The collection JSON contains the process environment: secret-like variables (`*PWD*`, `*SECRET*`, ...) are removed
  before DBSAT starts. After `collect`, `run_dbsat.sh` checks the collection JSON for the values of those variables
  and of the account password: a hit stops the run (exit 1, file name only, never the value); a missing or empty
  file is an error too.
- Output: `<LAB_DATA_BASE>/<lab>/shared/dbsat/out/<db>/dbsat_<pdb>.json` (collection) and
  `dbsat_<pdb>_report.{html,txt,xlsx,json}`. The reports describe the lab, never copy them into the repository.
- `discover` needs table statistics: `-g` (via `DBSAT_ARGS`) gathers missing ones first and changes the database.

## Verified 2026-12-16

DBSAT 26.1, `collect` and `report`, PDB `DEMOPDB`, branch run (scripts copied into the containers):

<!-- markdownlint-disable MD013 MD060 -->
| Container | perl | Result |
| --- | --- | --- |
| seclab-db26 (`oracle-free-labs:latest`) | no | collector and reporter ran, `WARN` partial assessment (database rules only) |
| seclab-db19 (trivadis/ora_db 19.27) | yes | collector and reporter ran, no warning |
<!-- markdownlint-restore -->

`DBSAT_USER` was dropped after both runs (`drop_dbsat_user.sql`, verification query: no rows).

## Not done

- The `discover` step was not run in the lab (only ported). It needs `script(1)` in the container (present in both
  images) and statistics on the scanned tables.
- DBSAT on `dict19`, `dict26`, `base*`, `audit26`, `dv26`: the script is generic (`--lab`, `--db`), but only seclab
  was run. The `db19` images of labs without `/opt/oracle/data` get no persistent JRE (the default target falls back
  to `/tmp/jre21`).
- CIS-CAT (a second assessment tool in oracle-free-labs) is not ported.
