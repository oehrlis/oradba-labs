--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: block1_keystore.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: Block 1 - WALLET_ROOT, planned restart, password keystore, master key
--              with backup, online encryption of TDE_PLAIN_TS.
--  Notes.....: - Arguments: &1 = ask (default) | env, see tde_pwd.sql.
--              - Run as SYSDBA in CDB$ROOT after block 0 (start state). Refuses if
--                WALLET_ROOT is already set: make reset LAB=tde26 first.
--              - WALLET_ROOT is static (SCOPE=SPFILE + restart); TDE_CONFIGURATION
--                is set after the restart. United mode: CONTAINER = ALL.
--              - Password keystore only - no auto-login here (block 3).
--              - Written after the 26ai documentation (see the lab README for what
--                was checked), run on 23.26.3 Free only once the lab is run.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------
WHENEVER SQLERROR EXIT SQL.SQLCODE
WHENEVER OSERROR EXIT FAILURE
SET FEEDBACK ON VERIFY OFF ECHO OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 160 PAGESIZE 100
COLUMN name FORMAT A20
COLUMN value FORMAT A50
COLUMN wrl_parameter FORMAT A45
COLUMN status FORMAT A20
COLUMN wallet_type FORMAT A16
COLUMN con_id FORMAT 999
COLUMN tablespace_name FORMAT A16
COLUMN encrypted FORMAT A9

@tde_wallet_root.sql
@tde_pwd.sql &1

BEGIN
  IF sys_context('userenv', 'con_name') <> 'CDB$ROOT' THEN
    RAISE_APPLICATION_ERROR(-20300, 'run block 1 in CDB$ROOT as SYSDBA');
  END IF;
  FOR r IN (SELECT value FROM v$parameter WHERE name = 'wallet_root' AND value IS NOT NULL) LOOP
    RAISE_APPLICATION_ERROR(-20301, 'WALLET_ROOT already set (' || r.value || ') - make reset LAB=tde26 first');
  END LOOP;
END;
/

PROMPT == Step 1: WALLET_ROOT folders and parameter (SPFILE only)
HOST mkdir -p "&wallet_root/tde"
ALTER SYSTEM SET wallet_root = '&wallet_root' SCOPE = SPFILE;

PROMPT == Step 2: planned restart - WALLET_ROOT is static
@tde_restart.sql
SELECT name, value FROM v$parameter WHERE name IN ('wallet_root', 'tde_configuration');

PROMPT == Step 3: TDE_CONFIGURATION (accepted once WALLET_ROOT is active)
ALTER SYSTEM SET tde_configuration = 'KEYSTORE_CONFIGURATION=FILE' SCOPE = BOTH;

PROMPT == Step 4: password keystore in WALLET_ROOT/tde, open for all containers
ADMINISTER KEY MANAGEMENT CREATE KEYSTORE IDENTIFIED BY "&&keystore_pwd";
ADMINISTER KEY MANAGEMENT SET KEYSTORE OPEN IDENTIFIED BY "&&keystore_pwd" CONTAINER = ALL;

PROMPT == Step 5: master keys for CDB$ROOT and all PDBs, with backup of the keystore
ADMINISTER KEY MANAGEMENT SET KEY USING TAG 'tde_initial' IDENTIFIED BY "&&keystore_pwd"
  WITH BACKUP USING 'tde_initial' CONTAINER = ALL;
UNDEFINE keystore_pwd
SELECT con_id, wrl_parameter, status, wallet_type FROM v$encryption_wallet ORDER BY con_id;

PROMPT == Step 6: encrypt TDE_PLAIN_TS online (new file, old one removed)
ALTER SESSION SET CONTAINER = TDEPDB1;
SET SERVEROUTPUT ON SIZE UNLIMITED
-- OMF (db_create_file_dest set): the encrypted copy gets a new OMF name and FILE_NAME_CONVERT is rejected
-- (ORA-28437, measured in demos/tde on seclab 23.26.3); without OMF FILE_NAME_CONVERT names the new file
DECLARE
  l_omf v$parameter.value%TYPE;
  l_sql VARCHAR2(400) := 'ALTER TABLESPACE tde_plain_ts ENCRYPTION ONLINE USING ''AES256'' ENCRYPT';
BEGIN
  SELECT value INTO l_omf FROM v$parameter WHERE name = 'db_create_file_dest';
  IF l_omf IS NULL THEN
    l_sql := l_sql || ' FILE_NAME_CONVERT = (''tde_plain_ts01.dbf'', ''tde_plain_ts01_enc.dbf'')';
  END IF;
  EXECUTE IMMEDIATE l_sql;
  dbms_output.put_line('- ' || l_sql);
END;
/
SELECT tablespace_name, encrypted FROM dba_tablespaces WHERE tablespace_name = 'TDE_PLAIN_TS';
ALTER SESSION SET CONTAINER = CDB$ROOT;
SET SERVEROUTPUT ON SIZE UNLIMITED
PROMPT == Done - tde_check.sql: scan must find 0 markers
-- EOF -------------------------------------------------------------------------
