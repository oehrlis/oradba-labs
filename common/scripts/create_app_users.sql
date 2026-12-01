----------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
----------------------------------------------------------------------------
--  Name......: create_app_users.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-01
--  Revision..: 0.2.0
--  Purpose...: Create the application accounts of the sample schemas TVD_HR and
--              SCOTT in the current PDB, for an application simulator:
--              TVD_HR_APPUSER / SCOTT_APPUSER   (R_DB_CONN + R_<SCHEMA>_RW)
--              TVD_HR_APPBATCH / SCOTT_APPBATCH (R_DB_CONN + R_<SCHEMA>_BATCH)
--              Roles R_DB_CONN (CREATE/ALTER SESSION), R_<SCHEMA>_RD (SELECT on
--              all tables, views, sequences), R_<SCHEMA>_RW (RD + DML on all
--              tables), R_<SCHEMA>_BATCH (RW). Profile P_LAB_APP with
--              FAILED_LOGIN_ATTEMPTS / PASSWORD_LOCK_TIME UNLIMITED, also for
--              the schema owners (the simulator logs in with a wrong password
--              on purpose; locking would end the test sessions).
--  Notes.....: - Run via run_sql_script.sh -p <PDB> -e LAB_APP_PWD
--                (value from lab.env, passed on stdin, never on argv).
--              - &1 = password of the four application accounts.
--              - Requires the schemas TVD_HR and SCOTT (create_tvd_hr.sql,
--                create_scott.sql) - fails if one is missing.
--              - Rerunnable, also while the simulator is connected: roles,
--                profile and accounts are kept and completed (password,
--                profile, grants), never dropped.
--              - Audit-concept roles and accounts (schema owner roles, DBA and
--                audit users, developer users) belong to the consumer's demo
--                setup, not to the lab (tasks/plan-audit26-migration.md).
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
----------------------------------------------------------------------------
SET VERIFY OFF
DEFINE app_pwd = "&1"

DECLARE
  l_count PLS_INTEGER;

  PROCEDURE exec_ddl(p_sql IN VARCHAR2) IS
  BEGIN
    EXECUTE IMMEDIATE p_sql;
  END exec_ddl;

  PROCEDURE ensure_role(p_role IN VARCHAR2) IS
  BEGIN
    SELECT COUNT(*) INTO l_count FROM dba_roles WHERE role = p_role;
    IF l_count = 0 THEN
      exec_ddl('CREATE ROLE ' || p_role);
      dbms_output.put_line('  created role ' || p_role);
    END IF;
  END ensure_role;

  PROCEDURE grant_schema(p_schema IN VARCHAR2) IS
  BEGIN
    SELECT COUNT(*) INTO l_count FROM dba_users WHERE username = p_schema;
    IF l_count = 0 THEN
      raise_application_error(-20001, 'schema ' || p_schema || ' missing - create it first');
    END IF;
    ensure_role('R_' || p_schema || '_RD');
    ensure_role('R_' || p_schema || '_RW');
    ensure_role('R_' || p_schema || '_BATCH');
    exec_ddl('GRANT R_' || p_schema || '_RD TO R_' || p_schema || '_RW');
    exec_ddl('GRANT R_' || p_schema || '_RW TO R_' || p_schema || '_BATCH');
    FOR o IN (SELECT object_name, object_type FROM dba_objects
              WHERE owner = p_schema
                AND object_type IN ('TABLE', 'VIEW', 'SEQUENCE')
                AND object_name NOT LIKE 'BIN$%'
              ORDER BY object_type, object_name) LOOP
      exec_ddl('GRANT SELECT ON ' || p_schema || '."' || o.object_name || '" TO R_' || p_schema || '_RD');
      IF o.object_type = 'TABLE' THEN
        exec_ddl('GRANT INSERT, UPDATE, DELETE ON ' || p_schema || '."' || o.object_name
                 || '" TO R_' || p_schema || '_RW');
      END IF;
    END LOOP;
    exec_ddl('ALTER USER ' || p_schema || ' PROFILE P_LAB_APP');
    dbms_output.put_line('  roles R_' || p_schema || '_RD/_RW/_BATCH granted, ' || p_schema || ' -> P_LAB_APP');
  END grant_schema;

  -- existing accounts are altered, not dropped: a connected simulator would block DROP USER (ORA-01940)
  PROCEDURE ensure_app_user(p_user IN VARCHAR2, p_role IN VARCHAR2) IS
  BEGIN
    SELECT COUNT(*) INTO l_count FROM dba_users WHERE username = p_user;
    IF l_count = 0 THEN
      exec_ddl('CREATE USER ' || p_user || ' IDENTIFIED BY "&&app_pwd" DEFAULT TABLESPACE users PROFILE p_lab_app');
      dbms_output.put_line('  created ' || p_user);
    ELSE
      exec_ddl('ALTER USER ' || p_user || ' IDENTIFIED BY "&&app_pwd" PROFILE p_lab_app ACCOUNT UNLOCK');
      dbms_output.put_line('  updated ' || p_user);
    END IF;
    exec_ddl('GRANT r_db_conn, ' || p_role || ' TO ' || p_user);
  END ensure_app_user;
BEGIN
  SELECT COUNT(*) INTO l_count FROM dba_profiles WHERE profile = 'P_LAB_APP';
  IF l_count = 0 THEN
    exec_ddl('CREATE PROFILE P_LAB_APP LIMIT FAILED_LOGIN_ATTEMPTS UNLIMITED PASSWORD_LOCK_TIME UNLIMITED');
  ELSE
    exec_ddl('ALTER PROFILE P_LAB_APP LIMIT FAILED_LOGIN_ATTEMPTS UNLIMITED PASSWORD_LOCK_TIME UNLIMITED');
  END IF;

  ensure_role('R_DB_CONN');
  exec_ddl('GRANT CREATE SESSION, ALTER SESSION TO R_DB_CONN');

  grant_schema('TVD_HR');
  grant_schema('SCOTT');

  ensure_app_user('TVD_HR_APPUSER', 'R_TVD_HR_RW');
  ensure_app_user('SCOTT_APPUSER', 'R_SCOTT_RW');
  ensure_app_user('TVD_HR_APPBATCH', 'R_TVD_HR_BATCH');
  ensure_app_user('SCOTT_APPBATCH', 'R_SCOTT_BATCH');
END;
/

UNDEFINE app_pwd
-- EOF ---------------------------------------------------------------------
