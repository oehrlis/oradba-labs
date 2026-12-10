#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: 03_tde_defaults.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.09
# Revision...: v0.1.0
# Purpose....: PQC evidence run - symmetric defaults of 19.33 at rest:
#              spelling of the tablespace encryption default parameter, its
#              effect on CREATE TABLESPACE ... ENCRYPTION ENCRYPT, the RMAN
#              default algorithm and the Data Pump default with ENCRYPTION=ALL.
# Notes......: - Runs inside the throwaway container as oracle, after
#                01_create_db.sh. Restarts the instance once (WALLET_ROOT).
#              - Keystore password = lab password from PQC_PWD_FILE, put into
#                the SQL by placeholder replacement, never echoed.
# Usage......: docker exec pqc19 bash /tmp/03_tde_defaults.sh [--help]
#              26ai Free: docker exec -e ORACLE_PDB=FREEPDB1 pqc26 bash /tmp/03_tde_defaults.sh
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail

readonly PQC_PWD_FILE="${PQC_PWD_FILE:-/tmp/.pwd}"
readonly PDB="${ORACLE_PDB:-PQCPDB1}"
readonly WROOT="${ORACLE_BASE}/admin/${ORACLE_SID}/wallet"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    echo "Usage: ${0##*/} - TDE / RMAN / Data Pump defaults (throwaway container)"
    exit 0
fi

# ------------------------------------------------------------------------------
# Function...: run_sql
# Purpose....: Run SQL from stdin as SYSDBA; @@PWD@@ is replaced by the password
#              (not echoed: the replaced text goes to sqlplus only)
# ------------------------------------------------------------------------------
run_sql() {
    local pwd sql
    pwd="$(cat "${PQC_PWD_FILE}")"
    sql="$(cat)"
    sql="${sql//@@PWD@@/${pwd}}"
    sql="${sql//@@WROOT@@/${WROOT}}"
    sqlplus -s / as sysdba <<< "${sql}"
}

main() {
    mkdir -p "${WROOT}/tde"
    echo "### $(date -u +%FT%TZ) $(sqlplus -v | grep -o 'Version [0-9.]*')"

    echo "### 1 parameter spelling, before any keystore"
    run_sql << 'SQL'
set echo on feedback on linesize 200
column ksppinm format a45
column ksppstvl format a12
select i.ksppinm, v.ksppstvl, v.ksppstdf
from   x$ksppi i join x$ksppcv v on v.indx = i.indx
where  lower(i.ksppinm) like '%tablespace_encryption%';
alter system set TABLESPACE_ENCRYPTION_DEFAULT_ALGORITHM = 'AES256' scope=memory;
alter system set "_TABLESPACE_ENCRYPTION_DEFAULT_ALGORITHM" = 'AES256' scope=memory;
select i.ksppinm, v.ksppstvl, v.ksppstdf
from   x$ksppi i join x$ksppcv v on v.indx = i.indx
where  lower(i.ksppinm) like '%tablespace_encryption%';
-- scope=memory only: the restart below returns to the default
alter system set wallet_root = '@@WROOT@@' scope=spfile;
shutdown immediate
startup
alter pluggable database all open;
SQL

    echo "### 2 keystore, master keys"
    run_sql << 'SQL'
set echo on feedback on
alter system set tde_configuration = 'KEYSTORE_CONFIGURATION=FILE' scope=both;
administer key management create keystore identified by "@@PWD@@";
administer key management set keystore open identified by "@@PWD@@" container=all;
administer key management set key identified by "@@PWD@@" with backup container=all;
SQL

    echo "### 3 tablespaces in ${PDB}: without and with the default parameter"
    run_sql << SQL
set echo on feedback on linesize 200
show parameter tablespace_encryption
alter session set container = ${PDB};
create tablespace pqc_ts_default datafile size 10m encryption encrypt;
alter session set container = CDB\$ROOT;
alter system set "_TABLESPACE_ENCRYPTION_DEFAULT_ALGORITHM" = 'AES256' scope=both;
alter session set container = ${PDB};
create tablespace pqc_ts_param datafile size 10m encryption encrypt;
create tablespace pqc_ts_explicit datafile size 10m encryption using 'AES128' encrypt;
column tablespace_name format a20
-- query from oracle-19c.md
SELECT t.name AS tablespace_name, e.encryptionalg, e.status
FROM   v\$encrypted_tablespaces e
JOIN   v\$tablespace t ON t.ts# = e.ts# AND t.con_id = e.con_id;
set linesize 250
select * from v\$encrypted_tablespaces;
SQL

    echo "### 4 RMAN"
    run_sql << 'SQL'
set linesize 200 pagesize 100
column algorithm_name format a12
column algorithm_description format a20
select algorithm_id, algorithm_name, algorithm_description, is_default, restore_only
from   v$rman_encryption_algorithms order by algorithm_id;
SQL
    rman target / <<< "show encryption algorithm;" | grep -iE 'CONFIGURE|algorithm'

    echo "### 5 Data Pump ENCRYPTION=ALL without ENCRYPTION_ALGORITHM (keystore open: transparent mode)"
    run_sql << SQL
create or replace directory pqc_dp as '/tmp';
create table system.pqc_dp_t as select level id from dual connect by level <= 10;
SQL
    rm -f /tmp/pqc_dp.dmp /tmp/pqc_dp.log
    expdp "'/ as sysdba'" schemas=SYSTEM include=TABLE:\"=\'PQC_DP_T\'\" \
        directory=pqc_dp dumpfile=pqc_dp.dmp logfile=pqc_dp.log encryption=all \
        2>&1 | grep -iE 'encrypt|ORA-|exported|completed' || true
    # dump file header: every item DBMS_DATAPUMP reports
    run_sql << SQL
set serveroutput on linesize 200
declare
  l_info ku\$_dumpfile_info;
  l_type number;
begin
  dbms_datapump.get_dumpfile_info('pqc_dp.dmp', 'PQC_DP', l_info, l_type);
  for i in 1 .. l_info.count loop
    dbms_output.put_line(l_info(i).item_code || ' = ' || l_info(i).value);
  end loop;
end;
/
SQL
}

main "$@"
