# audit26 app simulator

Python workload generator for the Unified Auditing lab (moved from `ora-db-audit-eng/lab/app`, 2026-12-01). Each
container connects to `AUDITPDB1` as an application account and loops: SELECTs, one INSERT/UPDATE/DELETE, now and
then a login with a wrong password (1 in 10) and a DDL attempt that fails (1 in 20). python-oracledb thin mode,
no Instant Client.

Opt-in: the services carry the compose profile `app`. Set `COMPOSE_PROFILES=app` in `labs/audit26/lab.env`, then
`make up LAB=audit26` builds the image `oradba-labs-audit26-app:local` and starts them after the database is
healthy; `make down LAB=audit26` stops them with the database. Without the profile the lab stays quiet.

<!-- markdownlint-disable MD013 MD060 -->
| Service | Account | Schema | Hostname | Address |
| --- | --- | --- | --- | --- |
| `app-classic` | `TVD_HR_APPUSER` | TVD_HR | `app-classic` | fixed `172.28.0.21` (on-prem application) |
| `app-paas` | `SCOTT_APPUSER` | SCOTT | `app-paas` (all replicas) | dynamic, `APP_PAAS_REPLICAS` |
| `app-k8s-1` .. `app-k8s-3` | `SCOTT_APPUSER` | SCOTT | `odb-svc-<10>-<5>` (pod style) | dynamic |
<!-- markdownlint-restore -->

The database has the fixed address `172.28.0.10` in the lab network `172.28.0.0/24`. The addresses and hostnames
match the conditions in `ora-db-audit-eng` (`IP_ADDRESS`, `HOST`), so its policies work unchanged.

Settings in `lab.env`: `LAB_APP_PWD` (password of the application accounts, created by the setup hook
`17_create_app_users_auditpdb1.sh`), `APP_SIM_INTERVAL` (seconds between iterations, default 30),
`APP_PAAS_REPLICAS` (default 1).

The off-path demo (`tst_offpath_demo.py`, direct access that bypasses the application) is a demo and stays with
its consumer, `ora-db-audit-eng`.

<!-- markdownlint-disable MD013 MD060 -->
| File | Purpose |
| --- | --- |
| `simulate.py` | workload loop, configured by environment (`DB_HOST`, `DB_SERVICE`, `APP_USER`, `APP_PASSWORD`, `SIMULATE_SCHEMA`, `SIMULATE_INTERVAL`) |
| `entrypoint.sh` | drops to the unprivileged user `appuser` |
| `Dockerfile` | `python:3.12-alpine` + `oracledb` |
| `requirements.txt` | Python dependencies |
<!-- markdownlint-restore -->
