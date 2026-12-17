#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: 06_component_versions.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.17
# Revision...: v1.0.0
# Purpose....: Compare the registered component versions (CDB$ROOT) with the
#              binary version; optionally run datapatch.
# Notes......: Issue #3: JAVAVM registered as 23.26.3 while the home is 23.26.4
#              (ORA-29548). Happens when the image changes under existing data
#              (new binary, old dictionary).
#              - LAB_DATAPATCH=true (default): run 'datapatch -verbose' on a
#                mismatch (minutes, changes the dictionary). A flashback to
#                LAB_BASELINE (make reset) reverts it, the next start repeats it.
#              - LAB_DATAPATCH=warn: only print the mismatch and the fix.
#              Never stops the startup: a failing check is a WARN, not an exit.
# Reference..: https://github.com/oehrlis/oradba-labs/issues/3
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -uo pipefail

MODE="${LAB_DATAPATCH:-true}"
case "$(printf '%s' "${MODE}" | tr '[:upper:]' '[:lower:]')" in
    true | yes | 1 | "") MODE=true ;;
    warn | false | no | 0) MODE=warn ;;
    *)
        echo "ERROR: LAB_DATAPATCH='${MODE}' unknown (true|warn) - using true" >&2
        MODE=true
        ;;
esac

# components whose registry version differs from the binary, "COMP_ID reg_version" per line
mismatch=$("${ORACLE_HOME}/bin/sqlplus" -s -L / as sysdba <<'SQL'
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 200
SELECT r.comp_id || ' ' || r.version_full
  FROM dba_registry r, v$instance i
 WHERE r.status NOT IN ('REMOVED', 'OPTION OFF')
   AND r.version_full IS NOT NULL
   AND r.version_full <> i.version_full;
SQL
) || true

if [[ -z "$(printf '%s' "${mismatch}" | tr -d '[:space:]')" ]]; then
    echo "INFO: component versions match the binary"
    exit 0
fi

echo "WARN: registered component versions differ from the binary version:" >&2
printf '%s\n' "${mismatch}" >&2
if [[ "${MODE}" != "true" ]]; then
    echo "WARN: ORA-29548 and similar errors follow. Fix: run '\${ORACLE_HOME}/OPatch/datapatch -verbose' in the" >&2
    echo "WARN: container, or set LAB_DATAPATCH=true in lab.env and restart the lab" >&2
    exit 0
fi

echo "INFO: LAB_DATAPATCH=true - running datapatch -verbose"
if "${ORACLE_HOME}/OPatch/datapatch" -verbose; then
    echo "INFO: datapatch finished"
else
    echo "WARN: datapatch failed (rc $?) - component versions unchanged" >&2
fi
exit 0
# - EOF ------------------------------------------------------------------------
