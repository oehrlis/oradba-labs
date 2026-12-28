--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: block2_restart_closed.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: Block 2 - restart with a password keystore: the keystore is closed, the
--              data cannot be read. Read the error, then block2_open.sql.
--  Notes.....: - Run as SYSDBA in CDB$ROOT after block 1. Needs no password.
--              - The error in step 3 is the point of the block (expected ORA-28365,
--                wallet is not open - to be confirmed in the lab run).
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------
WHENEVER SQLERROR EXIT SQL.SQLCODE
SET FEEDBACK ON VERIFY OFF ECHO OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 160 PAGESIZE 100
COLUMN wrl_parameter FORMAT A45
COLUMN status FORMAT A20
COLUMN wallet_type FORMAT A16
COLUMN con_id FORMAT 999

PROMPT == Step 1: restart (maintenance window, patch, crash - nobody opens the keystore)
@tde_restart.sql

PROMPT == Step 2: keystore after the restart
SELECT con_id, wrl_parameter, status, wallet_type FROM v$encryption_wallet ORDER BY con_id;

PROMPT == Step 3: read the data (error expected)
ALTER SESSION SET CONTAINER = TDEPDB1;
WHENEVER SQLERROR CONTINUE
SELECT COUNT(*) FROM tde_demo.customer_cards;
WHENEVER SQLERROR EXIT SQL.SQLCODE
ALTER SESSION SET CONTAINER = CDB$ROOT;
PROMPT == Password keystore: somebody has to open it after every restart - block2_open.sql
-- EOF -------------------------------------------------------------------------
