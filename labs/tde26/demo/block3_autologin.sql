--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: block3_autologin.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: Block 3 (prod side) - auto-login or local auto-login keystore, restart
--              without intervention, wallet files to the shared transport directory.
--  Notes.....: - Arguments: &1 = ask (default) | env (see tde_pwd.sql), &2 = auto | local.
--              - Run as SYSDBA in CDB$ROOT of tde26-db26 after block 1 (or 2). One
--                cwallet.sso per keystore directory: run it with auto, copy, then with
--                local (the second run replaces the file).
--              - Files go to /opt/oracle/data/transport/<type> (LAB_SHARED, mounted in
--                tde26-db26 and tde26-db26b). Then dev_import.sql <type> in tde26-db26b.
--              - local: per documentation the keystore can be opened only from the
--                computer on which it resides; auto: from other computers as well.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------
WHENEVER SQLERROR EXIT SQL.SQLCODE
WHENEVER OSERROR EXIT FAILURE
SET FEEDBACK ON VERIFY OFF ECHO OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 160 PAGESIZE 100
COLUMN wrl_parameter FORMAT A45
COLUMN status FORMAT A20
COLUMN wallet_type FORMAT A16
COLUMN con_id FORMAT 999

@tde_wallet_root.sql
@tde_pwd.sql &1
COLUMN 2 NEW_VALUE 2 NOPRINT
SELECT '' "2" FROM dual WHERE ROWNUM = 0;
DEFINE al_type = &2 none
COLUMN al_kw NEW_VALUE al_kw NOPRINT
SELECT CASE '&al_type' WHEN 'auto' THEN ' ' WHEN 'local' THEN 'LOCAL' ELSE 'BAD' END AS al_kw FROM dual;
BEGIN
  IF '&al_kw' = 'BAD' THEN
    RAISE_APPLICATION_ERROR(-20310, 'second argument must be auto or local');
  END IF;
  IF sys_context('userenv', 'con_name') <> 'CDB$ROOT' THEN
    RAISE_APPLICATION_ERROR(-20311, 'run block 3 in CDB$ROOT as SYSDBA');
  END IF;
END;
/

PROMPT == Step 1: keystore open (password) - CREATE AUTO_LOGIN needs the open password keystore
-- already open after block 1: the error is expected and harmless here
WHENEVER SQLERROR CONTINUE
ADMINISTER KEY MANAGEMENT SET KEYSTORE OPEN IDENTIFIED BY "&&keystore_pwd" CONTAINER = ALL;
WHENEVER SQLERROR EXIT SQL.SQLCODE

PROMPT == Step 2: &al_type auto-login keystore (cwallet.sso next to ewallet.p12)
ADMINISTER KEY MANAGEMENT CREATE &al_kw AUTO_LOGIN KEYSTORE FROM KEYSTORE IDENTIFIED BY "&&keystore_pwd";
UNDEFINE keystore_pwd

PROMPT == Step 3: wallet files to the transport directory /opt/oracle/data/transport/&al_type
HOST mkdir -p /opt/oracle/data/transport/&al_type && cp -p "&wallet_root/tde/ewallet.p12" "&wallet_root/tde/cwallet.sso" /opt/oracle/data/transport/&al_type/ && ls -l /opt/oracle/data/transport/&al_type

PROMPT == Step 4: restart - nobody opens anything
@tde_restart.sql
SELECT con_id, wrl_parameter, status, wallet_type FROM v$encryption_wallet ORDER BY con_id;
PROMPT == Next: tde26-db26b, dev_import.sql &al_type
-- EOF -------------------------------------------------------------------------
