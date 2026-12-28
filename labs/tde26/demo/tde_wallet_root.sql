-- tde_wallet_root.sql - defines &wallet_root: <diagnostic_dest>/dbconfig/<instance>/wallet
-- (Free: /opt/oracle/dbconfig/FREE/wallet; /opt/oracle/dbconfig is a bind mount of the lab)
COLUMN wallet_root NEW_VALUE wallet_root NOPRINT
SELECT RTRIM(value, '/') || '/dbconfig/' || sys_context('userenv', 'instance_name') || '/wallet' AS wallet_root
  FROM v$parameter WHERE name = 'diagnostic_dest';
-- EOF
