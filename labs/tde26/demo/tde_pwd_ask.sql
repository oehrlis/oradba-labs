-- stage: typed, not echoed. Deliberately no PL/SQL length check (it would put the password into V$SQL).
ACCEPT keystore_pwd CHAR PROMPT 'Keystore password (lab only, not echoed, 8+ chars): ' HIDE
-- EOF
