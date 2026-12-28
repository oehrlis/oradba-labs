-- -----------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
-- -----------------------------------------------------------------------------
--  Name......: 13_create_tde_canary_tdepdb1.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: v0.1.0
--  Purpose...: Starting point of the TDE demo: tablespace TDE_PLAIN_TS (not
--              encrypted) with TDE_DEMO.CUSTOMER_CARDS, 2000 rows, marker
--              TDE-LAB-CANARY and test card numbers (4111...) in every row.
--  Notes.....: - No keystore and no WALLET_ROOT here - setting them up is the demo.
--              - Idempotent: skips if TDE_PLAIN_TS exists.
--              - Datafile name explicit in the directory of the PDB SYSTEM file,
--                so that grep -a on the file works (demo/tde_check.sql).
--              - Test card numbers, no real data.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
-- -----------------------------------------------------------------------------
WHENEVER SQLERROR EXIT SQL.SQLCODE
SET LINESIZE 256 PAGESIZE 1000
SET SERVEROUTPUT ON FEEDBACK ON ECHO OFF TERMOUT ON VERIFY OFF

PROMPT - Switch to PDB TDEPDB1
ALTER SESSION SET CONTAINER=TDEPDB1;

DEFINE LOG_PREFIX = '13_create_tde_canary_tdepdb1'
DEFINE LOG_DIR    = '/opt/oracle/scripts/logs'
@/opt/oracle/common/scripts/define_logging_begin.sql
@/opt/oracle/common/scripts/require_pdb.sql

COLUMN pdb_dir NEW_VALUE pdb_dir NOPRINT
SELECT SUBSTR(file_name, 1, INSTR(file_name, '/', -1)) AS pdb_dir
  FROM dba_data_files WHERE tablespace_name = 'SYSTEM';

DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  SELECT COUNT(*) INTO l_cnt FROM dba_tablespaces WHERE tablespace_name = 'TDE_PLAIN_TS';
  IF l_cnt > 0 THEN
    dbms_output.put_line('- TDE_PLAIN_TS exists (skipping)');
    RETURN;
  END IF;
  EXECUTE IMMEDIATE 'CREATE TABLESPACE tde_plain_ts DATAFILE ''&pdb_dir.tde_plain_ts01.dbf'' SIZE 20M AUTOEXTEND OFF';
  EXECUTE IMMEDIATE 'CREATE USER tde_demo NO AUTHENTICATION DEFAULT TABLESPACE tde_plain_ts QUOTA UNLIMITED ON tde_plain_ts';
  EXECUTE IMMEDIATE 'CREATE TABLE tde_demo.customer_cards (id NUMBER NOT NULL, marker VARCHAR2(32) NOT NULL, '
    || 'card_no VARCHAR2(19) NOT NULL, CONSTRAINT customer_cards_pk PRIMARY KEY (id)) TABLESPACE tde_plain_ts';
  EXECUTE IMMEDIATE 'INSERT INTO tde_demo.customer_cards (id, marker, card_no) '
    || 'SELECT LEVEL, ''TDE-LAB-CANARY'', ''4111-1111-'' || TO_CHAR(MOD(LEVEL, 10000), ''FM0000'') || ''-1111'' '
    || 'FROM dual CONNECT BY LEVEL <= 2000';
  COMMIT;
  dbms_output.put_line('- TDE_DEMO.CUSTOMER_CARDS created in TDE_PLAIN_TS (2000 rows)');
END;
/
ALTER SYSTEM CHECKPOINT;

@/opt/oracle/common/scripts/define_logging_end.sql
-- EOF -------------------------------------------------------------------------
