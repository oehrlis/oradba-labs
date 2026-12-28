--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: block2_open.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: Block 2, second half - open the password keystore, data readable again.
--  Notes.....: Arguments: &1 = ask (default) | env, see tde_pwd.sql. Run as SYSDBA in CDB$ROOT.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------
WHENEVER SQLERROR EXIT SQL.SQLCODE
SET FEEDBACK ON VERIFY OFF ECHO OFF
SET LINESIZE 160 PAGESIZE 100
COLUMN wrl_parameter FORMAT A45
COLUMN status FORMAT A20
COLUMN wallet_type FORMAT A16
COLUMN con_id FORMAT 999
@tde_pwd.sql &1
ADMINISTER KEY MANAGEMENT SET KEYSTORE OPEN IDENTIFIED BY "&&keystore_pwd" CONTAINER = ALL;
UNDEFINE keystore_pwd
SELECT con_id, wrl_parameter, status, wallet_type FROM v$encryption_wallet ORDER BY con_id;
ALTER SESSION SET CONTAINER = TDEPDB1;
SELECT COUNT(*) AS rows_readable FROM tde_demo.customer_cards;
ALTER SESSION SET CONTAINER = CDB$ROOT;
-- EOF -------------------------------------------------------------------------
