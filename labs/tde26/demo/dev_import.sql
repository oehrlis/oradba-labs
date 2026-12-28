--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: dev_import.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: Block 3 (dev side) - a wallet copied from prod into tde26-db26b: does the
--              keystore open there?
--  Notes.....: - Argument: &1 = auto | local (directory below /opt/oracle/data/transport).
--              - Run as SYSDBA in CDB$ROOT of tde26-db26b (profile dev). Needs no password.
--              - db26b has its own database and no keys; the files carry the keys of prod.
--                What V$ENCRYPTION_WALLET shows is the result of the block, not
--                documented here - expected: auto opens, local does not (to be
--                confirmed in the lab run).
--              - Refuses if WALLET_ROOT is already set in db26b.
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

@tde_wallet_root.sql
COLUMN 1 NEW_VALUE 1 NOPRINT
SELECT '' "1" FROM dual WHERE ROWNUM = 0;
DEFINE al_type = &1 none
COLUMN al_ok NEW_VALUE al_ok NOPRINT
SELECT CASE WHEN '&al_type' IN ('auto', 'local') THEN 'OK' ELSE 'BAD' END AS al_ok FROM dual;
BEGIN
  IF '&al_ok' <> 'OK' THEN
    RAISE_APPLICATION_ERROR(-20320, 'argument must be auto or local');
  END IF;
  FOR r IN (SELECT value FROM v$parameter WHERE name = 'wallet_root' AND value IS NOT NULL) LOOP
    RAISE_APPLICATION_ERROR(-20321, 'WALLET_ROOT already set in this database (' || r.value || ')');
  END LOOP;
END;
/

PROMPT == Step 1: wallet files from prod into WALLET_ROOT/tde of this database
HOST mkdir -p "&wallet_root/tde" && cp -p /opt/oracle/data/transport/&al_type/ewallet.p12 /opt/oracle/data/transport/&al_type/cwallet.sso "&wallet_root/tde/" && ls -l "&wallet_root/tde"
ALTER SYSTEM SET wallet_root = '&wallet_root' SCOPE = SPFILE;

PROMPT == Step 2: restart (WALLET_ROOT is static)
@tde_restart.sql
ALTER SYSTEM SET tde_configuration = 'KEYSTORE_CONFIGURATION=FILE' SCOPE = BOTH;

PROMPT == Step 3: keystore in this database
SELECT con_id, wrl_parameter, status, wallet_type FROM v$encryption_wallet ORDER BY con_id;
PROMPT == If the keystore is still CLOSED here: one more restart shows whether a wallet file opens by itself
-- EOF -------------------------------------------------------------------------
