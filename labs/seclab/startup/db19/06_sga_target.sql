--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: 06_sga_target.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026.12.17
--  Revision..: v1.0.0
--  Purpose...: Floor for the SGA of seclab-db19 (sga_target / sga_max_size 1536M)
--  Notes.....: Must be executed as SYSDBA connected to CDB$ROOT.
--              The image's ASMM default (sga_target 768M) is too small for
--              parallel test suites: ORA-04031 (issue #2, 2026-12-11).
--              1536M fits the container limit DB19_MEM=3g (SGA + PGA + processes).
--              sga_max_size is static, so the floor goes into the spfile and
--              takes effect at the next restart - a flashback (make reset)
--              restarts the instance. Only raises, never lowers a larger value.
--              Skipped with AMM (memory_target set). Never stops the startup.
--  Reference.: https://github.com/oehrlis/oradba-labs/issues/2
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------

-- A failing floor must not stop the startup hooks ------------------------------
WHENEVER SQLERROR CONTINUE

-- SQL*Plus formatting ---------------------------------------------------------
SET LINESIZE 256 PAGESIZE 1000
SET SERVEROUTPUT ON FEEDBACK ON ECHO OFF TERMOUT ON VERIFY OFF

-- Begin logging ---------------------------------------------------------------
DEFINE LOG_PREFIX = '06_sga_target'
DEFINE LOG_DIR    = '/opt/oracle/scripts/logs'
@/opt/oracle/common/scripts/define_logging_begin.sql

@/opt/oracle/common/scripts/require_cdb_root.sql

-- Main ------------------------------------------------------------------------
DECLARE
    c_floor CONSTANT NUMBER := 1536 * 1024 * 1024;
    l_mem   NUMBER;
    l_cur   NUMBER;
    l_max   NUMBER;
    l_spf   NUMBER;
BEGIN
    SELECT TO_NUMBER(value) INTO l_mem FROM v$parameter WHERE name = 'memory_target';
    IF l_mem > 0 THEN
        DBMS_OUTPUT.PUT_LINE('sga_target: AMM active (memory_target ' || l_mem / 1048576 || 'M) - unchanged');
        RETURN;
    END IF;
    SELECT TO_NUMBER(value) INTO l_cur FROM v$parameter WHERE name = 'sga_target';
    SELECT TO_NUMBER(value) INTO l_max FROM v$parameter WHERE name = 'sga_max_size';
    SELECT NVL(MAX(TO_NUMBER(value)), 0) INTO l_spf FROM v$spparameter WHERE name = 'sga_target' AND isspecified = 'TRUE';
    IF l_spf >= c_floor THEN
        DBMS_OUTPUT.PUT_LINE('sga_target: spfile ' || l_spf / 1048576 || 'M, running ' || l_cur / 1048576
            || 'M / max ' || l_max / 1048576 || 'M - unchanged');
    ELSIF l_cur >= c_floor AND l_max >= c_floor THEN
        DBMS_OUTPUT.PUT_LINE('sga_target: running ' || l_cur / 1048576 || 'M - unchanged');
    ELSE
        EXECUTE IMMEDIATE q'[ALTER SYSTEM SET sga_max_size = 1536M SCOPE = SPFILE]';
        EXECUTE IMMEDIATE q'[ALTER SYSTEM SET sga_target = 1536M SCOPE = SPFILE]';
        DBMS_OUTPUT.PUT_LINE('sga_target: ' || l_cur / 1048576 || 'M -> 1536M (sga_max_size too), takes effect at the next restart');
    END IF;
END;
/

-- End logging -----------------------------------------------------------------
@/opt/oracle/common/scripts/define_logging_end.sql
-- EOF -------------------------------------------------------------------------
