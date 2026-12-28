--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: tde_check.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: What the audience sees: TDE parameters (memory vs spfile), keystore per
--              container, master keys, tablespace encryption in TDEPDB1, readability
--              through SQL and the clear-text scan of the datafile.
--  Notes.....: - Run as SYSDBA in CDB$ROOT. Read-only apart from a checkpoint.
--              - Before block 1: WALLET_ROOT empty, NOT_AVAILABLE, scan > 0.
--                After block 1: OPEN, ENCRYPTED YES, scan 0, rows still readable.
--              - The scan covers the datafile only. Clear text from before the
--                encryption stays in redo and backups.
--              - Adapted from demos/tde/check.sql.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------
SET FEEDBACK OFF VERIFY OFF
SET LINESIZE 180 PAGESIZE 100
COLUMN name            FORMAT A20
COLUMN memory          FORMAT A50
COLUMN spfile          FORMAT A50
COLUMN con_id          FORMAT 999
COLUMN wrl_parameter   FORMAT A45
COLUMN status          FORMAT A20
COLUMN wallet_type     FORMAT A16
COLUMN keystore_mode   FORMAT A8
COLUMN keys            FORMAT 999
COLUMN tablespace_name FORMAT A16
COLUMN encrypted       FORMAT A9
COLUMN encryptionalg   FORMAT A8
COLUMN file_name       FORMAT A100
COLUMN verdict         FORMAT A60

PROMPT == 1. TDE parameters: memory vs spfile (different = restart pending)
SELECT p.name, NVL(p.value, '-') AS memory, NVL(s.value, '-') AS spfile
  FROM v$parameter p LEFT JOIN v$spparameter s ON s.name = p.name AND s.sid = '*'
 WHERE p.name IN ('wallet_root', 'tde_configuration') ORDER BY p.name;

PROMPT == 2. Keystore per container
SELECT con_id, wrl_parameter, status, wallet_type, keystore_mode FROM v$encryption_wallet ORDER BY con_id;

PROMPT == 3. Master encryption keys per container
SELECT con_id, COUNT(*) AS keys FROM v$encryption_keys GROUP BY con_id ORDER BY con_id;

ALTER SESSION SET CONTAINER = TDEPDB1;
SET SERVEROUTPUT ON SIZE UNLIMITED

PROMPT == 4. TDE_PLAIN_TS in TDEPDB1
SELECT t.tablespace_name, t.encrypted, e.encryptionalg
  FROM dba_tablespaces t
  LEFT JOIN v$tablespace v ON v.name = t.tablespace_name
  LEFT JOIN v$encrypted_tablespaces e ON e.ts# = v.ts# AND e.con_id = v.con_id
 WHERE t.tablespace_name = 'TDE_PLAIN_TS';

DEFINE tde_df = '/nonexistent/no_tde_datafile'
COLUMN df NEW_VALUE tde_df NOPRINT
SELECT file_name AS df FROM dba_data_files WHERE tablespace_name = 'TDE_PLAIN_TS';
SELECT '&tde_df' AS file_name FROM dual;

PROMPT == 5. Readable through SQL? (TDE is transparent for authorised sessions)
-- an error here (keystore closed, ORA-28365) is part of the picture of block 2, not a script error
WHENEVER SQLERROR CONTINUE
SELECT CASE WHEN COUNT(*) = 0 THEN 'NO ROWS' ELSE 'READABLE - ' || COUNT(*) || ' rows' END AS verdict
  FROM tde_demo.customer_cards WHERE marker = 'TDE-LAB-CANARY';
WHENEVER SQLERROR EXIT SQL.SQLCODE

ALTER SESSION SET CONTAINER = CDB$ROOT;
SET SERVEROUTPUT ON SIZE UNLIMITED
ALTER SYSTEM CHECKPOINT;

PROMPT == 6. Clear text on disk: lines with TDE-LAB-CANARY in the datafile (0 = encrypted)
HOST grep -a -c TDE-LAB-CANARY "&tde_df" || true

PROMPT == 7. Wallet files
@tde_wallet_root.sql
HOST if [ -d "&wallet_root" ]; then ls -lR "&wallet_root"; else echo "- no &wallet_root"; fi
-- EOF -------------------------------------------------------------------------
