----------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
----------------------------------------------------------------------------
--  Name......: create_hr_sec.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-14
--  Revision..: 0.1.0 (framework, use cases follow)
--  Purpose...: Overlay schema HR_SEC on the Oracle Sample Schema HR:
--              synthetic sensitive columns, a tenant column and the
--              user / role skeleton for the security use cases
--              (docs/adr/0001-sample-schemas.md).
--  Notes.....: - Run as SYSDBA in a PDB, after create_hr.sql.
--              - Arguments: &1 = password for the HR_SEC_* demo accounts
--                (from lab.env via run_sql_script.sh -e, never on argv).
--              - HR_SEC owns only its own objects; HR is never modified.
--                HR_SEC references HR tables via grants and views.
--              - ALL DATA IS SYNTHETIC. No real personal data, no customer
--                data, no real IBANs (the IBANs below fail the checksum on
--                purpose, country code XX).
--              - Rerunnable: HR_SEC and its roles are dropped and recreated.
--              - Not tested against a database yet.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
----------------------------------------------------------------------------
SET VERIFY OFF
SET SERVEROUTPUT ON
DEFINE hr_sec_pwd = "&1"

-- Precondition: HR must exist ---------------------------------------------------
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO n FROM dba_users WHERE username = 'HR';
  IF n = 0 THEN
    RAISE_APPLICATION_ERROR(-20003, 'HR does not exist - run create_hr.sql first');
  END IF;
END;
/

-- Cleanup ----------------------------------------------------------------------
BEGIN
  FOR u IN (SELECT username FROM dba_users
             WHERE username IN ('HR_SEC','HR_SEC_HR_MGR','HR_SEC_AUDITOR','HR_SEC_TENANT_A','HR_SEC_TENANT_B')) LOOP
    EXECUTE IMMEDIATE 'DROP USER ' || u.username || ' CASCADE';
  END LOOP;
  FOR r IN (SELECT role FROM dba_roles
             WHERE role IN ('HR_SEC_HR_MANAGER','HR_SEC_AUDITOR','HR_SEC_EMPLOYEE','HR_SEC_TENANT_ADMIN')) LOOP
    EXECUTE IMMEDIATE 'DROP ROLE ' || r.role;
  END LOOP;
END;
/

-- Schema owner -------------------------------------------------------------------
CREATE USER hr_sec NO AUTHENTICATION
  DEFAULT TABLESPACE users QUOTA UNLIMITED ON users;
GRANT CREATE SESSION, CREATE TABLE, CREATE VIEW, CREATE SEQUENCE, CREATE PROCEDURE TO hr_sec;
GRANT SELECT ON hr.employees TO hr_sec WITH GRANT OPTION;
GRANT SELECT ON hr.departments TO hr_sec WITH GRANT OPTION;

-- Roles (names only; privileges per use case) ----------------------------------------
-- These are the targets that CMU / Entra / OUD groups map to (global roles or
-- directory groups), see the use cases below.
CREATE ROLE hr_sec_hr_manager;
CREATE ROLE hr_sec_auditor;
CREATE ROLE hr_sec_employee;
CREATE ROLE hr_sec_tenant_admin;

-- Demo accounts: local, password from the caller; replaced by directory users
-- in the CMU / Entra / OUD use cases (TBD) ------------------------------------------
CREATE USER hr_sec_hr_mgr IDENTIFIED BY "&&hr_sec_pwd" DEFAULT TABLESPACE users;
-- user names differ from the role names: users and roles share one namespace (ORA-01920)
CREATE USER hr_sec_aud_usr IDENTIFIED BY "&&hr_sec_pwd" DEFAULT TABLESPACE users;
CREATE USER hr_sec_tenant_a IDENTIFIED BY "&&hr_sec_pwd" DEFAULT TABLESPACE users;
CREATE USER hr_sec_tenant_b IDENTIFIED BY "&&hr_sec_pwd" DEFAULT TABLESPACE users;
GRANT CREATE SESSION TO hr_sec_hr_mgr, hr_sec_aud_usr, hr_sec_tenant_a, hr_sec_tenant_b;
GRANT hr_sec_hr_manager TO hr_sec_hr_mgr;
GRANT hr_sec_auditor TO hr_sec_aud_usr;
GRANT hr_sec_employee TO hr_sec_tenant_a, hr_sec_tenant_b;

-- Objects of the overlay ---------------------------------------------------------------
ALTER SESSION SET CURRENT_SCHEMA = hr_sec;

-- Tenants: the multi-tenant key for VPD / RAS / Deep Data Security (TBD use cases)
CREATE TABLE tenants (
  tenant_id   NUMBER(4)     CONSTRAINT tenants_pk PRIMARY KEY,
  tenant_name VARCHAR2(40)  NOT NULL
);
INSERT INTO tenants VALUES (1, 'Tenant A (synthetic)');
INSERT INTO tenants VALUES (2, 'Tenant B (synthetic)');

-- Sensitive attributes per HR employee: one row per HR.EMPLOYEES row, synthetic.
-- Columns are chosen to be found by Data Safe sensitive data discovery and to
-- carry masking / redaction / TSDP policies (TBD use cases).
CREATE TABLE employee_private (
  employee_id    NUMBER(6)     CONSTRAINT emp_priv_pk PRIMARY KEY,
  tenant_id      NUMBER(4)     NOT NULL CONSTRAINT emp_priv_tenant_fk REFERENCES tenants,
  national_id    VARCHAR2(16),   -- synthetic national identifier (format NNN.NNNN.NNNN.NN)
  iban           VARCHAR2(34),   -- synthetic, country code XX, invalid on purpose
  birth_date     DATE,
  private_email  VARCHAR2(60),   -- synthetic, domain example.invalid
  salary_bonus   NUMBER(8,2),    -- salary detail beyond HR.EMPLOYEES.SALARY
  salary_note    VARCHAR2(80)
);

-- Synthetic data: deterministic, derived from the employee id; tenant by id parity
INSERT INTO employee_private
SELECT e.employee_id,
       CASE MOD(e.employee_id, 2) WHEN 0 THEN 1 ELSE 2 END,
       '756.' || TO_CHAR(MOD(e.employee_id * 7919, 10000), 'FM0000') || '.'
              || TO_CHAR(MOD(e.employee_id * 104729, 10000), 'FM0000') || '.'
              || TO_CHAR(MOD(e.employee_id, 100), 'FM00'),
       'XX00 0000 ' || TO_CHAR(MOD(e.employee_id * 31337, 10000), 'FM0000') || ' '
              || TO_CHAR(MOD(e.employee_id * 7, 10000), 'FM0000') || ' 0',
       DATE '1970-01-01' + MOD(e.employee_id * 97, 9000),
       'emp' || e.employee_id || '@example.invalid',
       ROUND(e.salary * 0.1, 2),
       'synthetic note ' || e.employee_id
  FROM hr.employees e;
COMMIT;

-- Convenience view: HR data with the tenant column (the object a VPD / RAS policy
-- would be attached to - TBD per use case)
CREATE VIEW employees_v AS
SELECT e.employee_id, e.first_name, e.last_name, e.email, e.department_id, e.salary,
       p.tenant_id
  FROM hr.employees e
  JOIN employee_private p ON p.employee_id = e.employee_id;

ALTER SESSION SET CURRENT_SCHEMA = sys;

-- Minimal grants; everything beyond is a use case -----------------------------------------
GRANT SELECT ON hr_sec.employees_v TO hr_sec_hr_manager, hr_sec_auditor;
GRANT SELECT ON hr_sec.tenants TO hr_sec_hr_manager;

-- Use cases (TBD, one task each, each fills in a block below) ---------------------------------
-- TBD-1 Data Safe: sensitive data discovery, masking format per column of EMPLOYEE_PRIVATE
-- TBD-2 Data redaction: policies on national_id / iban / salary_bonus (role-dependent)
-- TBD-3 VPD / RAS / Deep Data Security: tenant isolation on EMPLOYEES_V by TENANT_ID
-- TBD-4 CMU / Entra / OUD: map directory groups to the four HR_SEC_* roles, replace the demo accounts
-- TBD-5 TSDP: sensitive types for the columns above
-- TBD-6 Unified Audit: policies on EMPLOYEE_PRIVATE (pair AUDIT with NOAUDIT)

UNDEFINE hr_sec_pwd
-- EOF ---------------------------------------------------------------------
