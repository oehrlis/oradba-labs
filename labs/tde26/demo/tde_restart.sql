-- tde_restart.sql - SHUTDOWN IMMEDIATE / STARTUP in this container and open every PDB.
-- WALLET_ROOT is static. On Free 23.26.3 the container keeps running (measured in demos/tde on seclab, not yet on tde26).
SHUTDOWN IMMEDIATE
STARTUP
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  FOR r IN (SELECT name FROM v$pdbs WHERE open_mode = 'MOUNTED' AND name <> 'PDB$SEED') LOOP
    EXECUTE IMMEDIATE 'ALTER PLUGGABLE DATABASE "' || r.name || '" OPEN';
    dbms_output.put_line('- opened ' || r.name);
  END LOOP;
END;
/
-- EOF
