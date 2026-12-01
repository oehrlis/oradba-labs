# Claim 6 - Build origin: where the 23.26.4 behaviour comes from

Question: are the registry Free images built 1:1 from the public build files in
[oracle/docker-images](https://github.com/oracle/docker-images/tree/main/OracleDatabase/SingleInstance), and where
would an issue or a fix for the 23.26.4 behaviour have to go? Trigger: the answer from Oracle on 2026-12-01 - the
registry images have no PM, open an issue on GitHub or propose a fix.

- Date: 2026-12-01, arm64, images as pinned in `README.md`
- Public sources: `main` at `e8be1c6e0` (2026-11-19); open
  [PR #3144](https://github.com/oracle/docker-images/pull/3144) "Container Improvements- SingleInstance changes",
  head `bd3ab43f1` (opened 2026-10-09, last update 2026-11-06, no reviews, no comments, 95 files)
- Method: scripts extracted from both images as root (`docker run --user root ... tar`), compared with `cmp` /
  `diff` against `main` and the PR head (`gh api`); issue search with `gh`; one runtime repro. No database was
  started except the repro containers `repro-free-*` (no ports, removed afterwards)

## Results

<!-- markdownlint-disable MD013 MD060 -->
| # | Statement | Result | Evidence |
| --- | --- | --- | --- |
| 6a | The registry Free images are built 1:1 from `main` | refuted | `main` builds Free from `dockerfiles/23.26.0/Containerfile.free`: `FROM oraclelinux:8`, RPM 23.26.2; no commit for 23.26.2, .3 or .4. Image 23.26.4: Oracle Linux 9.8, base pinned by digest, `com.oracle.database.base.image.chain.path` label. Image 23.26.3 already ships scripts that `main` does not have in that form |
| 6b | The prebuilt logic of 23.26.4 is public | confirmed - only in open PR #3144 | `startPrebuilt.sh`, `configurePrebuiltPdb.sh`, `managePDB.sh` are byte-identical (`cmp`) between PR head and image; PR CMD `exec $ORACLE_BASE/startPrebuilt.sh` = image CMD |
| 6c | The DBCA templates were removed on purpose | confirmed | PR #3144 `extensions/prebuiltdb/build/prepareFreeImage.sh` lines 20-21 delete everything below `$ORACLE_HOME/assistants/dbca/templates`; the image has the empty directory, `/etc/init.d/oracle-free-26ai` line 48 still sets `TEMPLATE_NAME=FREE_Database.dbc` (-> DBT-10508, claim 2a) |
| 6d | PR #3144 reproduces the 23.26.4 image | refuted | PR keeps `FROM oraclelinux:8`; core scripts differ from the image: `runOracle.sh` 33, `runUserScripts.sh` 22, `createDB.sh` 354, `configTcps.sh` 11 changed lines |
| 6e | The strict startup hooks (claim 3c) are public | refuted (not found) | image `runOracle.sh.orig` lines 540-542 `runUserScripts.sh ... \|\| exit $?` with the comment "Failed startup scripts must fail container startup and image creation."; neither `main` nor PR #3144 has it (`runUserScripts.sh` in the PR has no exit status tracking) |
| 6f | The empty-mount behaviour is already reported | related only | no hit for `startPrebuilt`, `prebuilt-oradata`, `DBT-10508`, `23.26.4` (repo and GitHub-wide). Documented so far: no mount = prebuilt, mount = new database with setup scripts (maintainer statement 2024-03-18 in [#2590](https://github.com/oracle/docker-images/issues/2590), note added 2024-11-20, also [#2644](https://github.com/oracle/docker-images/issues/2644)) - 23.26.4 breaks exactly the mount case |
| 6g | Repro of the mail commands | confirmed | see below |
<!-- markdownlint-restore -->

Side findings:

- Upstream README (`OracleDatabase/SingleInstance/README.md`, Free section): the SID for Free is always `FREE` and
  cannot be changed, `ORACLE_SID` / `ORACLE_PDB` are not to be set for Free. Claim 2b is therefore documented
  behaviour, not a defect
- Image 23.26.4 env `INSTALL_FILE_1` still names the 23.26.3 el9 RPM while `sqlplus -v` reports 23.26.4 (claim 3)
- Pull requests titled "Sync gitlab master singleinstance" (#3113, #3116, #3118, August 2026) point to an internal
  source that is synced to GitHub in batches (inferred from the titles)
- External pull requests need a signed Oracle Contributor Agreement (stalled PR #3110)

## Control flow 23.26.4 on an empty bind mount

Line numbers: image `/opt/oracle/scripts/base/runOracle.sh.orig` (the live `/opt/oracle/runOracle.sh` is a 69-byte
wrapper that sources the True Cache overlay and this file).

1. CMD `exec $ORACLE_BASE/startPrebuilt.sh`
2. `startPrebuilt.sh`: if `TRUE_CACHE` is not `true` and the tarball exists, and `oradata` has no entry
   (`find -mindepth 1 -maxdepth 1`) or an extraction marker is left over: extract `prebuilt-oradata.tar.gz` into
   `$ORACLE_BASE`, then `exec runOracle.sh`. No switch to skip the extraction
3. `runOracle.sh.orig` line 444: `.FREE.created` and `oradata/FREE` exist -> existing-database branch (start,
   `configurePrebuiltPdb.sh`, `setPassword.sh`)
4. The setup hooks are only in the create branch (line 518 `scripts/extensions/setup`, line 521 `scripts/setup`) -
   they never run
5. Startup hooks after the database is open, every start (lines 541-542), now with `|| exit $?`

23.26.3 has no `startPrebuilt.sh` (CMD `runOracle.sh`); its prebuilt database lives in the image's `oradata`, an
empty bind mount hides it, so line 444 is false and the create branch runs DBCA and then `setup/`.

## Repro 2026-12-01

Exactly the commands sent to Oracle: empty bind directory for `oradata`, one setup script that prints
`SETUP-RAN`, `ORACLE_PWD` set, nothing else.

| Image | Ready after | Log | `SETUP-RAN` |
| --- | --- | --- | --- |
| `23.26.4.0` | 31 s | "Expanding prebuilt database files." | missing |
| `23.26.3.0` | 107 s | "Database creation complete" | present |

## Where an issue or fix goes

- A pull request against `main` cannot fix this: the prebuilt code is not on `main`, and `main` is not the build
  input of the registry image
- The prebuilt code is under review in PR #3144 - the place for a review comment on `startPrebuilt.sh` (a mounted
  empty directory is treated like "no mount")
- A new issue is justified: no duplicate, it references #2590 / #2644 (documented mount behaviour) and PR #3144,
  and adds what the maintainers usually ask for (image tag and digest, `docker info`, run command, log)
- Fix variants (sketch, nothing built):
  - restore the DBCA templates (about 428 MB) and add a strictly parsed opt-out to `startPrebuilt.sh`
    (e.g. `PREBUILT_DB=false`) - restores the 23.26.3 behaviour including create-time parameters
  - keep the tarball, have `startPrebuilt.sh` write a marker after the extraction and run `setup/` once in the
    existing-database branch after the database is open; remove the marker only after success
  - in both cases: log the name of a failing startup script before `exit`

Decision on issue vs. review comment: Stefan, after the answer from Oracle to the follow-up of 2026-12-01.
