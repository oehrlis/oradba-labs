# oradba-labs hook: application accounts for the app simulator in AUDITPDB1, password from lab.env via stdin
bash /opt/oracle/common/scripts/run_sql_script.sh -p AUDITPDB1 -e LAB_APP_PWD create_app_users.sql
