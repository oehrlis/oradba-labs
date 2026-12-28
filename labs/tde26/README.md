# tde26 - TDE lab, 26ai Free, CDB FREE + TDEPDB1

The starting point is a database **without keystore and without `WALLET_ROOT`**: setting them up is the demo, not the
setup. The lab shows what the choice of the keystore means in operation (planned restart, closed keystore after a
restart, auto-login against theft of the wallet file, key care and loss of the wallet) - each block is one operational
consequence, not syntax. HSM and OKV are not part of the lab (they need an appliance or a service); External Store
is not built either (see the open points).

| Item | Value |
| --- | --- |
| Image (`lab.env`) | plain `container-registry.oracle.com/database/free:23.26.3.0` (not 23.26.4, see [setup contract](../../docs/setup-contract.md)) |
| CDB / PDB | `FREE` / `TDEPDB1` (`FREEPDB1` dropped) |
| Ports | `127.0.0.1:1579` (db26), `127.0.0.1:1580` (db26b, profile `dev`) |
| Containers | `tde26-db26` (prod role), `tde26-db26b` (dev role, only with `COMPOSE_PROFILES=dev`) |
| Accounts in `TDEPDB1` | `LAB_ADMIN` (DBA in the PDB), `LAB_USER` (CREATE SESSION), `TDE_DEMO` (schema only, owns `CUSTOMER_CARDS`) |
| Data | tablespace `TDE_PLAIN_TS` (not encrypted), `TDE_DEMO.CUSTOMER_CARDS`: 2000 rows, marker `TDE-LAB-CANARY`, test card numbers |
| Mechanics | Oracle container contract: bind mounts, configuration only through the image's `setup/` and `startup/`, no own init layer. NOARCHIVELOG, no restore point (`LAB_BASELINE=none`), no recovery area handling |

## Reset by copy (not flashback)

Flashback does not undo TDE: controlfile (master key activation), spfile (`WALLET_ROOT`, `TDE_CONFIGURATION`) and the
wallet files lie outside the flashback set. This lab therefore resets by a **cold copy of the finished data
directory** (`LAB_RESET=copy` in `lab.env`, only this lab), a host-side tool like `make fra`:

```bash
make up LAB=tde26 # first start: database creation, setup/ runs once (Free about 2-3 min)
make golden LAB=tde26 # once, in the start state: stop cleanly, save oradata + dbconfig, start again
# with the second container: set COMPOSE_PROFILES=dev in lab.env, make up again, then make golden (needs both running)
# ... demo ...
make reset LAB=tde26 # asks, stops cleanly, puts the saved state back (wallet files included), starts again
make reset LAB=tde26 YES=1 # without the question
```

- `make golden` refuses when `WALLET_ROOT` is already set (it would save the demo's end state) and needs the
  containers running first. The copy lives in `<LAB_DATA_BASE>/tde26/golden/<db>/`; `make down PURGE=1` and
  `make rebuild` remove it with the data - run `make golden` again afterwards.
- Both commands stop the containers with `docker stop` (grace period 2 min, `SHUTDOWN IMMEDIATE`) and insist on exit
  code 0 before they touch a file. Copy and restore run in a **one-off container** of the same image and mounts
  (`common/scripts/lab_copy.sh`, as root so that `cp -a` keeps the owner), never in the database container.
- `make reset` without `--yes` needs a terminal for the question and names the lab. It deletes the current data and
  wallet files of every service that has a copy.
- The second container is saved and restored too when it has data.
- Seconds are not proven: the time of a copy depends on the size of the data directory. Measure it at the first run.

## Demo blocks (`labs/tde26/demo/`)

Short own scripts, run as SYSDBA in the container. The demo directory is mounted read-only at `/opt/oracle/demo`.

| Block | Script | What happens | Operational consequence |
| --- | --- | --- | --- |
| 0 | `block0_start.sql` | clear text in the datafile (`grep -a`), no keystore | plain text lies on the disk |
| 1 | `block1_keystore.sql` | `WALLET_ROOT`, planned restart, `TDE_CONFIGURATION`, password keystore, master key with backup, online encryption | the restart is planned; `CONTAINER = ALL` in united mode |
| 2 | `block2_restart_closed.sql`, `block2_open.sql` | restart: keystore closed, data not readable (read the error); then open it | a password keystore needs somebody after every restart |
| 3 | `block3_autologin.sql <ask\|env> auto\|local`, then `dev_import.sql auto\|local` in `tde26-db26b` | auto-login or local auto-login, restart without intervention, wallet files to the dev container | convenience against theft of the wallet file |
| 4 | `block4_keys.sql` | rekey with backup, keystore backup, wallet directory lost (restart without it), back from the backup | back up the wallet apart from the data; loss means data loss |

`tde_check.sql` shows the state at any time (parameters memory against spfile, keystore per container, master keys,
`ENCRYPTED`, readability through SQL, marker scan of the datafile, wallet files). The blocks follow each other: each
one assumes the state the previous one left. After a wrong turn: `make reset LAB=tde26`.

```bash
# stage: the block asks for the keystore password (ACCEPT ... HIDE), needs a terminal
docker exec -it tde26-db26 bash /opt/oracle/demo/run_block.sh block1_keystore.sql
# tests: the password comes from lab.env (TDE_KEYSTORE_PWD), over stdin only
docker exec tde26-db26 bash /opt/oracle/demo/run_block.sh env block1_keystore.sql
# state at any time
docker exec -it tde26-db26 bash /opt/oracle/demo/run_block.sh block0_start.sql
# block 3, both container (COMPOSE_PROFILES=dev in lab.env, make up again)
docker exec -it tde26-db26 bash /opt/oracle/demo/run_block.sh block3_autologin.sql auto
docker exec -it tde26-db26b bash /opt/oracle/demo/run_block.sh dev_import.sql auto
```

Keystore password: generated in `lab.env` (`TDE_KEYSTORE_PWD`) for tests, typed on stage. It is never a literal in a
script, never on a command line and not in a log: `run_block.sh env` hands it to sqlplus on stdin, the blocks run with
`ECHO OFF` and `VERIFY OFF` and undefine it after use. Whether the statement text shows up in `V$SQL` is not
measured here (the oracle documentation pages read for this lab say nothing about redaction).

Lab only: the auto-login keystores of block 3 are a demonstration. In production a password keystore with an external
store or OKV/HSM, never auto-login alone.

## Checked against the 26ai documentation, and what was not

Read in the Oracle AI Database 26ai documentation (SQL Language Reference `ADMINISTER KEY MANAGEMENT`, reference
pages `WALLET_ROOT`, `TDE_CONFIGURATION`, `V$ENCRYPTION_WALLET`, `ALTER TABLESPACE`):

- `CREATE KEYSTORE` without path with `WALLET_ROOT` set (file `tde/ewallet.p12`), `SET KEYSTORE OPEN ... CONTAINER`,
  `BACKUP KEYSTORE USING ... IDENTIFIED BY ... TO '<dir>'` (backup file `ewallet_<timestamp>_<id>.p12`),
  `CREATE [LOCAL] AUTO_LOGIN KEYSTORE FROM KEYSTORE`, a local auto-login keystore opens only on the computer where it
  resides, `TDE_CONFIGURATION` needs `WALLET_ROOT`, `STATUS` values `OPEN`, `CLOSED`, `NOT_AVAILABLE`,
  `OPEN_NO_MASTER_KEY`

Not confirmed in the documentation (the syntax diagrams are images, the pages give no example) and therefore only as
good as the earlier measurement in `demos/tde` on 23.26.3 (seclab) - the first run on this lab decides:

- the order of the clauses in `SET KEY USING TAG ... IDENTIFIED BY ... WITH BACKUP USING ... CONTAINER = ALL`
- `ALTER TABLESPACE ... ENCRYPTION ONLINE USING 'AES256' ENCRYPT` and its behaviour with OMF (`FILE_NAME_CONVERT`)
- that `WALLET_ROOT` needs a restart (the reference only says not modifiable)
- `WALLET_TYPE` values `PASSWORD`, `AUTOLOGIN`, `LOCAL_AUTOLOGIN` (the page lists `FILE`, `OKV`, `UNKNOWN`)
- everything after "expected" in the block headers: `ORA-28365` with a closed keystore, auto-login opens on the dev
  container and local auto-login does not, the status in `tde26-db26b`

## First run (check list)

```bash
make up LAB=tde26 # 1. database created, setup/ ran: make verify shows TDEPDB1 and the three accounts
docker exec tde26-db26 bash /opt/oracle/demo/run_block.sh env block0_start.sql # 2. scan > 0, WALLET_ROOT empty
make golden LAB=tde26 # 3. note the time; exit code 0 of the stop is checked by the tool
docker exec tde26-db26 bash /opt/oracle/demo/run_block.sh env block1_keystore.sql # 4. restart in the session keeps the container?
docker exec tde26-db26 bash /opt/oracle/demo/run_block.sh env block0_start.sql # 5. scan 0, ENCRYPTED YES, rows readable
make reset LAB=tde26 YES=1 # 6. note the time; then block0 again: scan > 0, WALLET_ROOT empty, no wallet files
```

Then blocks 2 to 4 in order (with `env`), and block 3 with `COMPOSE_PROFILES=dev` (`make up LAB=tde26` creates
`tde26-db26b` from the same hooks, `make golden` again before the demo). Anything that differs from the "expected"
lines in the block headers is a finding, not a script error to paper over.

## Open points

- First run not done (sequence in "First run" above): times, the restart inside the container
  (`SHUTDOWN` / `STARTUP` in the session, measured only on seclab 23.26.3), exit code 0 of `docker stop`, and the
  copy time are unmeasured.
- Block 5 (clone independence: prod keystore in the dev container, online rekey) is not built; the demo blocks stop at
  the key transport.
- External Store, a key administration account with `SYSKM` and a 19c branch (`tde19`) are not built.
- `demos/tde` on `seclab` stays as it is (the five-minute version for the hold-my-beer round).
