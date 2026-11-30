----------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
----------------------------------------------------------------------------
--  Name......: configure_entra_id.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-11-30
--  Revision..: 0.1.0
--  Purpose...: Microsoft Entra ID (OAuth2 token) logon in the current PDB:
--              identity provider parameters, one exclusive global user, one
--              shared global user, one global role and a LOGON audit policy.
--  Notes.....: - Run via configure_entra_id.sh (values from lab.env, passed on
--                stdin by run_sql_script.sh, never on argv).
--              - &1 tenant ID, &2 DB app (client) ID, &3 application ID URI,
--                &4 Entra user for the exclusive schema (UPN).
--              - Names: LUKE (exclusive), EMPIRE (shared, App Role DB_SHARED),
--                role EMPIRE_READ (App Role DB_READ), policy ORADBA_ENTRA_LOGON.
--              - Rerunnable: drops and recreates users, role and policy.
--                remove_entra_id.sql reverts everything (NOAUDIT included).
--              - Clients need TCPS (enable_tcps.sh), the DB needs outbound
--                HTTPS to the Entra key endpoint.
--  Reference.: docs.oracle.com 26 dbseg "Authenticating and Authorizing
--              Microsoft Entra ID Users for Oracle Databases"
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
----------------------------------------------------------------------------
SET VERIFY OFF
DEFINE entra_tenant_id = "&1"
DEFINE entra_app_id = "&2"
DEFINE entra_app_id_uri = "&3"
DEFINE entra_user_exclusive = "&4"

-- identity provider (PDB scope)
ALTER SYSTEM SET identity_provider_type = AZURE_AD SCOPE = BOTH;
ALTER SYSTEM SET identity_provider_config =
  '{"application_id_uri":"&&entra_app_id_uri","tenant_id":"&&entra_tenant_id","app_id":"&&entra_app_id"}'
  SCOPE = BOTH;

-- clean slate: audit policy first (NOAUDIT before DROP), then users and role
BEGIN
  -- NOAUDIT needs the same BY clause the policy was enabled with (ORA-46361 otherwise)
  FOR p IN (SELECT entity_name FROM audit_unified_enabled_policies
            WHERE policy_name = 'ORADBA_ENTRA_LOGON') LOOP
    IF p.entity_name = 'ALL USERS' THEN
      EXECUTE IMMEDIATE 'NOAUDIT POLICY oradba_entra_logon';
    ELSE
      EXECUTE IMMEDIATE 'NOAUDIT POLICY oradba_entra_logon BY "' || p.entity_name || '"';
    END IF;
  END LOOP;
  FOR p IN (SELECT DISTINCT policy_name FROM audit_unified_policies
            WHERE policy_name = 'ORADBA_ENTRA_LOGON') LOOP
    EXECUTE IMMEDIATE 'DROP AUDIT POLICY oradba_entra_logon';
  END LOOP;
  FOR u IN (SELECT username FROM dba_users WHERE username IN ('LUKE','EMPIRE')) LOOP
    EXECUTE IMMEDIATE 'DROP USER ' || u.username || ' CASCADE';
  END LOOP;
  FOR r IN (SELECT role FROM dba_roles WHERE role = 'EMPIRE_READ') LOOP
    EXECUTE IMMEDIATE 'DROP ROLE ' || r.role;
  END LOOP;
END;
/

-- exclusive mapping: one Entra user = one schema
CREATE USER luke IDENTIFIED GLOBALLY AS 'AZURE_USER=&&entra_user_exclusive';
GRANT CREATE SESSION TO luke;

-- shared mapping: every user holding App Role DB_SHARED lands in EMPIRE
CREATE USER empire IDENTIFIED GLOBALLY AS 'AZURE_ROLE=DB_SHARED';
GRANT CREATE SESSION TO empire;

-- global role: granted at logon to holders of App Role DB_READ
CREATE ROLE empire_read IDENTIFIED GLOBALLY AS 'AZURE_ROLE=DB_READ';
GRANT select_catalog_role TO empire_read;

-- LOGON audit for both global users (paired: NOAUDIT above and in remove_entra_id.sql)
CREATE AUDIT POLICY oradba_entra_logon ACTIONS LOGON;
AUDIT POLICY oradba_entra_logon BY luke, empire;

UNDEFINE entra_tenant_id entra_app_id entra_app_id_uri entra_user_exclusive
-- EOF ---------------------------------------------------------------------
