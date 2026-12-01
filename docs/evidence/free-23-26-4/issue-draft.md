# Issue draft - oracle/docker-images, Free 23.26.4.0

Status: draft 2026-12-01, not posted. Target: new issue on
[oracle/docker-images](https://github.com/oracle/docker-images/issues), or the root-cause part as a review comment
on [PR #3144](https://github.com/oracle/docker-images/pull/3144) - Stefan decides after the answers from Oracle.
Every statement is backed by `06-build-origin.md`, `02-dbca-template.md` and `03-startup.md` in this folder.

Title: Free 23.26.4.0: empty bind-mounted oradata gets the prebuilt database, setup scripts never run (regression
from 23.26.3.0)

---

## Summary

With `container-registry.oracle.com/database/free:23.26.4.0` (= `latest`), an empty host directory mounted on
`/opt/oracle/oradata` no longer creates a new database. The image extracts its prebuilt database instead, so the
scripts in `/opt/oracle/scripts/setup` never run. With `23.26.3.0` the same command creates a new database and runs
the setup scripts.

This is the case the maintainers confirmed in #2590 (2024-03-18): without a mount the prebuilt database is used and
only startup scripts run; with a mount a fresh database is created and setup scripts run too (see also #2644).
23.26.4.0 changes the mount case without a note.

## Environment

- Images: `free:23.26.4.0` index digest `sha256:f5a1791bf5628fd1a97e07584ff5ac5537da5021c23e70f5083f48c8fcd6476e`,
  `free:23.26.3.0` index digest `sha256:f988b0c04c4c386cd306a2a914c0d7a9702d83acc31b064a28ad8eb6278a8fba`
- Docker Desktop 29.8.2 (client and server), linux/arm64, macOS host; not tested on amd64

## Steps to reproduce

```bash
mkdir -p o s && chmod 777 o && echo 'echo SETUP-RAN' > s/01_marker.sh
docker run -d --name f -e ORACLE_PWD=Welcome_1 -v $PWD/o:/opt/oracle/oradata -v $PWD/s:/opt/oracle/scripts/setup container-registry.oracle.com/database/free:23.26.4.0
sleep 180; docker logs f | grep -E 'Expanding|SETUP-RAN|DATABASE IS READY'
```

Repeat with `23.26.3.0` after `docker rm -f f` and with an empty `o`.

## Expected

As with 23.26.3.0 (ready after 107 s): "Database creation complete", `SETUP-RAN`, "DATABASE IS READY TO USE!".

## Actual

23.26.4.0 (ready after 31 s): "Expanding prebuilt database files.", "DATABASE IS READY TO USE!", no `SETUP-RAN`.
Nothing in the log says that the setup scripts were skipped.

## Root cause

1. The image CMD is `exec $ORACLE_BASE/startPrebuilt.sh`. `startPrebuilt.sh` (lines 23-35) extracts
   `prebuilt-oradata.tar.gz` whenever `oradata` has no entry. A mounted empty directory counts as "no data", and
   there is no switch to skip the extraction (only `TRUE_CACHE=true`).
2. `scripts/base/runOracle.sh.orig` line 444 then finds `.FREE.created` and takes the existing-database branch.
   The setup scripts are only called in the create branch (lines 518 and 521).
3. The create path cannot be used as a fallback: the DBCA templates directory is empty, while
   `/etc/init.d/oracle-free-26ai` line 48 still sets `TEMPLATE_NAME=FREE_Database.dbc`. Overriding the command
   with `runOracle.sh` on an empty directory fails with `[FATAL] [DBT-10508]`.

`startPrebuilt.sh`, `configurePrebuiltPdb.sh` and `managePDB.sh` in the image are byte-identical to the files in
the open PR #3144, whose `extensions/prebuiltdb/build/prepareFreeImage.sh` (lines 20-21) also deletes the DBCA
templates. `main` does not contain this code, so I am not sure where a fix should go.

## Second change: failing startup scripts stop the container silently

`runOracle.sh.orig` lines 541-542 now call the startup scripts with `|| exit $?`, and `runUserScripts.sh` returns
the first non-zero status. A startup SQL script that hits an error (ORA-00942 in my test) stops the container with
exit 1. 23.26.3.0 logged the error and kept running. The intent is clear from the comment in the script, but the
log does not name the failing script. This code is in neither `main` nor PR #3144.

## Suggestion

- Treat a mounted empty `oradata` as before (create a new database and run the setup scripts), or offer a strictly
  parsed opt-out such as `PREBUILT_DB=false`; this needs the DBCA templates back in the image
- Alternatively keep the prebuilt database, but run the setup scripts once after the extraction (marker written by
  `startPrebuilt.sh`, removed only after the setup scripts succeeded)
- Log the name of a failing startup script before the container exits
- Document the 23.26.4 behaviour on the registry page; it still describes the 23.26.3 behaviour

## Questions

- Is the prebuilt-only behaviour for an empty mounted directory intended from 23.26.4 on?
- Are the registry images built from the files in this repository? If yes, is PR #3144 the right place for a fix
  to `startPrebuilt.sh`?

Full evidence (static and runtime, arm64):
<https://github.com/oehrlis/oradba-labs/tree/main/docs/evidence/free-23-26-4>
