----------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
----------------------------------------------------------------------------
--  Name......: remove_entra_id.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-11-30
--  Revision..: 0.1.0
--  Purpose...: Revert configure_entra_id.sql in the current PDB: NOAUDIT and
--              drop the LOGON policy, drop LUKE, EMPIRE, EMPIRE_READ, reset the
--              identity provider parameters.
--  Notes.....: Run via configure_entra_id.sh --remove. Rerunnable.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
----------------------------------------------------------------------------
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
ALTER SYSTEM RESET identity_provider_config SCOPE = BOTH;
ALTER SYSTEM RESET identity_provider_type SCOPE = BOTH;
-- EOF ---------------------------------------------------------------------
