-- tde_pwd.sql - keystore password for a demo block: &1 = ask (default, ACCEPT ... HIDE) | env.
-- env: run_block.sh has defined keystore_pwd from TDE_KEYSTORE_PWD on stdin before the block starts.
-- The password is never a literal in a script and never part of a SELECT (V$SQL).
COLUMN 1 NEW_VALUE 1 NOPRINT
SELECT '' "1" FROM dual WHERE ROWNUM = 0;
DEFINE pwd_mode = &1 ask
COLUMN pwd_script NEW_VALUE pwd_script NOPRINT
SELECT CASE '&pwd_mode' WHEN 'ask' THEN 'tde_pwd_ask.sql' WHEN 'env' THEN 'tde_pwd_env.sql' ELSE 'tde_pwd_bad.sql' END AS pwd_script FROM dual;
@&pwd_script
-- EOF
