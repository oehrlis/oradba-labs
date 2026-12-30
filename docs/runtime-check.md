# Container runtime check: docker, podman, colima

`scripts/lab_runtime_check.sh` compares container runtimes for one lab (default `base19`) and prints the result
as a Markdown table. It installs nothing, uses no sudo and reads no password. The runtime is chosen with the
existing `COMPOSE` switch (`make up LAB=base19 COMPOSE=podman`); the default stays `docker`, the data stays a
bind mount (`LAB_STORAGE=bind`, `docs/setup-contract.md`).

Status: first real run 2026-12-30 with `base19` on arm64 (Docker Desktop 29.10, Podman 6.2 rootless, Colima
0.10): all three runtimes created and restarted the lab, healthy, `verify` green. `podman compose` delegates to
`docker-compose`; the bind-mount owner inside the container is `54321:54321 oracle` on all three without any
change, rootless included. The tests run against stand-ins (`tests/lab_runtime_check_test.sh`).

## What is recorded per runtime

| Item | Source |
| --- | --- |
| Version | `docker --version`, `podman --version`, `colima version` plus the docker CLI |
| Rootless | `podman info` (`Host.Security.Rootless`); docker and colima: `docker info` security options |
| Image architecture | `<cli> image inspect` of `DB19_IMAGE:DB19_VERSION` from `labs/<lab>/lab.env[.example]` |
| Host architecture | `uname -m` |
| Compose tool | `docker compose version`; `podman compose version` with the provider it delegates to |
| Bind-mount owner | `<cli> exec <container> stat` of `/opt/oracle/oradata` (expected `54321:54321 oracle`, type `bind`) |
| Healthcheck | `.State.Health.Status` of the container (the lab healthcheck is `lab_health.sh`) |
| First creation | seconds of `make up` on an empty data directory (dbca) |
| Later start | seconds of `make down` (no PURGE) followed by a timed `make up` on the same data |

A value the script cannot read is written as `SKIP: <reason and command>`, never left empty. The times include
what `make up` does after the start (baseline, verify) - the same for every runtime, so the comparison holds.

## Run

Colima uses the docker CLI. Select its context for the run only with `DOCKER_CONTEXT=colima` (or globally with
`docker context use colima`); the script refuses to put Docker Desktop numbers into the colima column and never
switches the context itself. Careful: `colima start` switches the **global** docker context to colima on its own -
every other docker call on the machine then talks to Colima until you switch back (`docker context use
desktop-linux` for Docker Desktop). One runtime at a time, the
others stopped (same port `127.0.0.1:1561` and container name).

```bash
# 1. Podman: image into the Podman store, lab up (installation is not part of the script)
docker save oradba/database:19.33-ee | podman load
scripts/lab_runtime_check.sh time podman create --dry-run
scripts/lab_runtime_check.sh time podman create --yes
make verify LAB=base19 COMPOSE=podman
scripts/lab_runtime_check.sh collect podman

# 2. Later start on the same data
scripts/lab_runtime_check.sh time podman start --yes

# 3. docker and colima the same way, then the table
scripts/lab_runtime_check.sh report
```

`time create` refuses a non-empty data directory (it would measure a start); empty it yourself with
`make down LAB=base19 PURGE=1`, which the script never runs. `time start` runs `make down` without `PURGE`.
Results are kept in `~/.cache/oradba-labs/runtime-check/<runtime>.kv` (`--out` or `LAB_RUNTIME_OUT` change it), so
the 20-minute creation and the other runtimes can be done on different days.

## Which commands honour COMPOSE

Checked 2026-12-28 (`grep` over the repo). `COMPOSE` is the container CLI itself (`docker`, `podman`): the lab
code calls `${COMPOSE} compose ...`, `${COMPOSE} exec ...`, `${COMPOSE} inspect ...`.

| Place | Before | Now |
| --- | --- | --- |
| `Makefile` exports `COMPOSE`, `labctl.sh`, `lab_verify.sh`, `lab_fra_check.sh`, `dict_snapshot.sh`, `feature_probe.sh`, `demos/database-vault/run.sh` | honour it | unchanged |
| `Makefile` target `probe` (`docker ps` at parse time) | hard-wired | `$(COMPOSE) ps` |
| `Makefile` target `lint-compose` (`docker compose config`) | hard-wired | `$(COMPOSE) compose` |
| `common/scripts/lab_dbsat.sh` (`docker exec`, `docker inspect`) | hard-wired | `${COMPOSE}` (default docker) |
| `common/scripts/provide_jre.sh` (all `docker` calls) | hard-wired | `${COMPOSE}` (default docker) |
| `common/scripts/lab_verify.sh` message text | named `docker port` | `${COMPOSE} port` |

The default is `docker` everywhere, so behaviour with `COMPOSE` unset is unchanged. Not verified with a real
Podman, three points to watch in the first run:

- `labctl.sh` calls `podman compose ...`, which delegates to an installed provider (`docker-compose` or
  `podman-compose`). The table shows which one it found. The label filter `com.docker.compose.project` in
  `labctl.sh` and `lab_verify.sh` is the Docker Compose label; whether the provider sets it is not known.
- `provide_jre.sh` streams `cp ... -` into `exec -i tar`; `podman cp` to stdout was not tested.
- `Makefile` target `probe` and `lab_dbsat.sh` were switched, not run.
