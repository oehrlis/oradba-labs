# base19 - Oracle Database 19c EE, CDB + LABPDB1, Unified Audit pure

Plain 19c base lab: CDB `CDB19` with the standard PDB `LABPDB1` and the core configuration of
oracle-free-labs `labdb` (`db_domain`, profiles, audit tablespace and policies, `USERS`).

| Item | Value |
| --- | --- |
| Image | `oradba/database:19.33-ee` (`lab.env`, built locally in oradba-docker) |
| Port | `127.0.0.1:1561` -> 1521 |
| Services | `cdb19.oradba.ch`, `labpdb1.oradba.ch` |
| First start | dbca (template without seed), about 20 min on arm64; later starts under 1 min |

```bash
make up LAB=base19
make connect LAB=base19
make reset LAB=base19
make down LAB=base19          # PURGE=1 also removes the data
```

The image follows the Oracle container contract (`docs/setup-contract.md`): data in `/opt/oracle/oradata`,
`setup/db19/` runs once after the create, `startup/db19/` at every start - both by the image. The hooks are the
`labdb` hooks without the Free-only ones. A new image with a higher RU (`DB19_VERSION`) runs `datapatch` on the
next start on the same data; a lower RU does not start (ORA-01804) - `make down LAB=base19 PURGE=1` first.
Until 2026-12-11 the lab ran on `trivadis/ora_db:19.27.0.0` (data under `/u01`).
