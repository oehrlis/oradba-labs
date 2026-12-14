----------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
----------------------------------------------------------------------------
--  Name......: create_hr.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-14
--  Revision..: 0.1.0
--  Purpose...: Install the Oracle Sample Schema HR in the current PDB from
--              a local checkout of github.com/oracle-samples/db-sample-schemas
--              (replaces create_tvd_hr.sql, see docs/adr/0001-sample-schemas.md).
--  Notes.....: - Run as SYSDBA in a PDB (require_pdb.sql is called first).
--              - Input (SQL*Plus defines, set by the caller before the call):
--                SAMPLE_SCHEMAS_DIR = checkout, default
--                  /opt/oracle/common/samples/db-sample-schemas
--                SAMPLE_SCHEMAS_TAG = expected release tag, default v23.3
--                  (PIN TO BE CHECKED against the release list)
--                HR_FORCE = YES|NO, default NO; YES drops an existing HR
--                  and installs it again, NO skips an existing HR
--              - The checkout is provided by the caller (read-only mount),
--                this script never fetches anything.
--              - No passwords in this file: HR is created by the sample
--                installer with the password argument below. The lab does
--                not log in as HR; the account is locked at the end.
--              - Not tested against a database yet. TBD: verify the
--                argument list of human_resources/hr_install.sql in the
--                pinned tag (password, tablespaces, log directory).
--  License...: Licensed under the Universal Permissive License v 1.0 as
--              shown at http://oss.oracle.com/licenses/upl.
----------------------------------------------------------------------------
SET VERIFY OFF
SET SERVEROUTPUT ON

-- Defaults --------------------------------------------------------------------
COLUMN v_dir NEW_VALUE SAMPLE_SCHEMAS_DIR NOPRINT
SELECT NVL('&&SAMPLE_SCHEMAS_DIR','/opt/oracle/common/samples/db-sample-schemas') AS v_dir FROM dual;
COLUMN v_tag NEW_VALUE SAMPLE_SCHEMAS_TAG NOPRINT
SELECT NVL('&&SAMPLE_SCHEMAS_TAG','v23.3') AS v_tag FROM dual;
COLUMN v_force NEW_VALUE HR_FORCE NOPRINT
SELECT UPPER(NVL('&&HR_FORCE','NO')) AS v_force FROM dual;
COLUMN v_exists NEW_VALUE HR_EXISTS NOPRINT
SELECT TO_CHAR(COUNT(*)) AS v_exists FROM dba_users WHERE username = 'HR';
COLUMN v_run NEW_VALUE HR_RUN NOPRINT

PROMPT - Sample Schemas: tag &SAMPLE_SCHEMAS_TAG. in &SAMPLE_SCHEMAS_DIR.

-- Switch values must be exact, anything else is an error (no silent default) ---
BEGIN
  IF '&HR_FORCE.' NOT IN ('YES','NO') THEN
    RAISE_APPLICATION_ERROR(-20002, 'HR_FORCE must be YES or NO, got: &HR_FORCE.');
  END IF;
END;
/

-- Decide: install / skip / reinstall -------------------------------------------
SELECT CASE
         WHEN &HR_EXISTS. = 0 THEN 'install'
         WHEN '&HR_FORCE.' = 'YES' THEN 'reinstall'
         ELSE 'skip'
       END AS v_run
  FROM dual;
PROMPT - HR: &HR_RUN.

-- Drop only on an explicit force -------------------------------------------------
BEGIN
  IF '&HR_RUN.' = 'reinstall' THEN
    EXECUTE IMMEDIATE 'DROP USER hr CASCADE';
  END IF;
END;
/

-- Install via the sample installer (relative @@ calls resolve from its own directory)
-- TBD: arguments as defined by the pinned tag; values here are the expected form
-- (HR password, default tablespace, temporary tablespace, log directory).
-- The password is generated for the session and never printed or stored.
COLUMN v_pwd NEW_VALUE HR_PWD NOPRINT
SELECT DBMS_RANDOM.STRING('x', 24) || 'aA1#' AS v_pwd FROM dual;

-- SQL*Plus cannot branch around an @ call, so the call line is a substitution
-- variable: a PROMPT when HR is skipped, the installer call otherwise.
-- TBD: append the installer arguments (&HR_PWD. etc.) once the pinned tag is known.
COLUMN v_call NEW_VALUE HR_CALL NOPRINT
SELECT CASE WHEN '&HR_RUN.' = 'skip' THEN 'PROMPT - HR exists, nothing to do (HR_FORCE=YES to reinstall)'
            ELSE '@&SAMPLE_SCHEMAS_DIR./human_resources/hr_install.sql' END AS v_call
  FROM dual;
&HR_CALL.

-- Keep the account unusable for logins, the labs read HR through grants ----------
BEGIN
  FOR u IN (SELECT username FROM dba_users WHERE username = 'HR') LOOP
    EXECUTE IMMEDIATE 'ALTER USER hr ACCOUNT LOCK';
  END LOOP;
END;
/

UNDEFINE HR_PWD HR_CALL HR_RUN HR_EXISTS

PROMPT - HR rows (EMPLOYEES, DEPARTMENTS):
SELECT (SELECT COUNT(*) FROM hr.employees) AS employees,
       (SELECT COUNT(*) FROM hr.departments) AS departments
  FROM dual;
-- EOF ---------------------------------------------------------------------
