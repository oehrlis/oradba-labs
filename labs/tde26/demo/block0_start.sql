--------------------------------------------------------------------------------
-- OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
--------------------------------------------------------------------------------
--  Name......: block0_start.sql
--  Author....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
--  Editor....: Stefan Oehrli
--  Date......: 2026-12-28
--  Revision..: 0.1.0
--  Purpose...: Block 0 - starting point: clear text on the disk. No keystore, no WALLET_ROOT.
--  Notes.....: Run as SYSDBA in CDB$ROOT. Read-only.
--  License...: Apache License Version 2.0, January 2004 as shown
--              at http://www.apache.org/licenses/
--------------------------------------------------------------------------------
WHENEVER SQLERROR EXIT SQL.SQLCODE
PROMPT == Block 0: the card numbers lie in clear text in the datafile
@tde_check.sql
-- EOF -------------------------------------------------------------------------
