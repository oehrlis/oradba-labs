--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: block4_keys.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: Block 4 - key care: rekey with backup, keystore backup, then the loss of the
--              wallet directory (restart without it) and the way back from the backup.
--  Notes.....: - Arguments: &1 = ask (default) | env (see tde_pwd.sql).
--              - Run as SYSDBA in CDB$ROOT of tde26-db26 with the keystore OPEN
--                (after block 1, 2 or 3). Ends with a password keystore OPEN: the
--                auto-login file of block 3 is moved away with the wallet directory
--                and not restored.
--              - The wallet directory is moved to WALLET_ROOT/tde_lost and moved back
--                at the end, never deleted. If the block stops in between, move it back
--                by hand: mv WALLET_ROOT/tde_lost WALLET_ROOT/tde (after rm -r of an
--                empty tde).
--              - Backup file: ewallet_<timestamp>_<tag>.p12 (documented default).
--              - Expected: ORA-28365 while the keystore is missing (to be confirmed).
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------
WHENEVER SQLERROR EXIT SQL.SQLCODE
WHENEVER OSERROR EXIT FAILURE
SET FEEDBACK ON VERIFY OFF ECHO OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 160 PAGESIZE 100
COLUMN wrl_parameter FORMAT A45
COLUMN status FORMAT A22
COLUMN wallet_type FORMAT A16
COLUMN con_id FORMAT 999
COLUMN keys FORMAT 999

@tde_wallet_root.sql
@tde_pwd.sql &1

BEGIN
  IF sys_context('userenv', 'con_name') <> 'CDB$ROOT' THEN
    RAISE_APPLICATION_ERROR(-20400, 'run block 4 in CDB$ROOT as SYSDBA');
  END IF;
  FOR r IN (SELECT COUNT(*) c FROM v$encryption_wallet WHERE con_id = 1 AND status = 'OPEN') LOOP
    IF r.c = 0 THEN
      RAISE_APPLICATION_ERROR(-20401, 'keystore is not OPEN - blocks 1 and 2 first');
    END IF;
  END LOOP;
END;
/

PROMPT == Step 1: master keys per container before the rekey
SELECT con_id, COUNT(*) AS keys FROM v$encryption_keys GROUP BY con_id ORDER BY con_id;

PROMPT == Step 2: rekey - new master key, keystore backup first (the tablespace key stays, only its wrapping changes)
ADMINISTER KEY MANAGEMENT SET KEY USING TAG 'tde_rekey' IDENTIFIED BY "&&keystore_pwd"
  WITH BACKUP USING 'tde_rekey' CONTAINER = ALL;
SELECT con_id, COUNT(*) AS keys FROM v$encryption_keys GROUP BY con_id ORDER BY con_id;

PROMPT == Step 3: keystore backup into a directory next to the wallet (keep it apart from the data in real life)
HOST mkdir -p "&wallet_root/backup"
ADMINISTER KEY MANAGEMENT BACKUP KEYSTORE USING 'tde_manual' IDENTIFIED BY "&&keystore_pwd" TO '&wallet_root/backup/';
HOST ls -l "&wallet_root/backup"
UNDEFINE keystore_pwd

PROMPT == Step 4: the wallet directory is lost - shut down, move it away, start
SHUTDOWN IMMEDIATE
HOST mv "&wallet_root/tde" "&wallet_root/tde_lost" && mkdir "&wallet_root/tde"
STARTUP
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  FOR r IN (SELECT name FROM v$pdbs WHERE open_mode = 'MOUNTED' AND name <> 'PDB$SEED') LOOP
    EXECUTE IMMEDIATE 'ALTER PLUGGABLE DATABASE "' || r.name || '" OPEN';
  END LOOP;
END;
/
SELECT con_id, wrl_parameter, status, wallet_type FROM v$encryption_wallet ORDER BY con_id;
ALTER SESSION SET CONTAINER = TDEPDB1;
WHENEVER SQLERROR CONTINUE
SELECT COUNT(*) FROM tde_demo.customer_cards;
WHENEVER SQLERROR EXIT SQL.SQLCODE
ALTER SESSION SET CONTAINER = CDB$ROOT;

PROMPT == Step 5: back from the backup (the newest ewallet_*_tde_manual.p12), open with the password
@tde_pwd.sql &1
HOST cp -p "$(ls -t "&wallet_root"/backup/ewallet_*_tde_manual.p12 | head -n 1)" "&wallet_root/tde/ewallet.p12"
ADMINISTER KEY MANAGEMENT SET KEYSTORE OPEN IDENTIFIED BY "&&keystore_pwd" CONTAINER = ALL;
UNDEFINE keystore_pwd
SELECT con_id, wrl_parameter, status, wallet_type FROM v$encryption_wallet ORDER BY con_id;
ALTER SESSION SET CONTAINER = TDEPDB1;
SELECT COUNT(*) AS rows_readable FROM tde_demo.customer_cards;
ALTER SESSION SET CONTAINER = CDB$ROOT;
HOST rm -rf "&wallet_root/tde_lost"
PROMPT == Done - the backup was taken after the rekey, so it holds the current master key
-- EOF -------------------------------------------------------------------------
