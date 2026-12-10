# PQC lab run 19.33 / 26ai - evidence (2026-12-09)

Lab answers to the open questions of the post-quantum cryptography topic: crypto provider switch in 19.33, the
TLS 1.3 key-exchange group Oracle negotiates for `TLS_KEY_EXCHANGE_GROUPS`, ezTLS, and the AES-128 defaults at
rest. Every row below is a test that ran here; anything else is marked as not tested.

## Setup

- **19.33:** `oradba/database:19.33-ee` (Oracle Linux 8.10, linux/arm64), `opatch lspatches`: Database RU
  19.33.0.0.261020 (39915792), OJVM RU 19.33.0.0.261020 (39803650), Data Pump bundle 19.33 (40057600), one-offs
  40180925, 40130806, 40127726, 40096495. The image has the Oracle home only, so the CDB `CDB19` with PDB
  `PQCPDB1` was created with dbca in a throwaway container ([raw/01_create_db.sh](raw/01_create_db.sh)); TCPS
  by hand with orapki, self-signed RSA 2048 / SHA-256 ([raw/02_tcps.sh](raw/02_tcps.sh)). A second container
  `pqc19cli` from the same image (legacy provider, no database) served as an independent 19.33 client
- **26ai:** Oracle AI Database 26ai Free 23.26.4.0 (`container-registry.oracle.com/database/free:23.26.4.0`,
  prebuilt database `FREE` / `FREEPDB1`), TCPS through the image's `configTcps.sh` via
  [common/scripts/enable_tcps.sh](../../../common/scripts/enable_tcps.sh) as startup hook (RSA 2048). No EE
  23.26.4 image was available
- All containers `docker run --rm` on a private Docker network, no host ports, no bind mounts; removed after the
  run. Lab password generated per run, passed as file, never on a command line or in a log
- **Method:** for every variant [raw/tls_probe.sh](raw/tls_probe.sh) writes the server and client `sqlnet.ora`
  parameters, restarts the listener, captures with `tcpdump` in the container, connects with SQL*Plus and reads
  `SYS_CONTEXT('USERENV', 'NETWORK_PROTOCOL' | 'TLS_VERSION' | 'TLS_CIPHERSUITE')` and
  `V$SESSION_CONNECT_INFO.NETWORK_SERVICE_BANNER`. [raw/tls_groups.py](raw/tls_groups.py) decodes ClientHello
  (offered groups, key share), ServerHello / HelloRetryRequest (selected group) and the TLS 1.2
  ServerKeyExchange (ECDHE curve) from the pcap. Driver: [raw/run_variants.sh](raw/run_variants.sh) with the
  `raw/variants-*.txt` files; client and server in the same container unless stated
- Cross-check: `openssl s_client -tls1_3 -groups <g>` (OpenSSL 3.5.8 in the 26ai container) against both
  listeners ([raw/openssl-crosscheck.txt](raw/openssl-crosscheck.txt))

Two handshakes per connection: every TCPS connection shows two complete TLS handshakes on the same TCP stream.
The first follows the listener configuration, the second the server `sqlnet.ora` - with
`TLS_KEY_EXCHANGE_GROUPS=ml-kem` in the server `sqlnet.ora` the first handshake still selects X25519MLKEM768 and
only the second sends a HelloRetryRequest; with an `ec`-only client and a `hybrid` server the first handshake
succeeds and the second fails. The tables give the second (server process) handshake unless stated. Which
process performs which handshake is inferred from this behaviour, not documented.

## Results

<!-- markdownlint-disable MD013 MD060 -->

### Question 1 - `crypto_provider.py` in 19.33

| Step | Command | Output / observation | Raw |
| --- | --- | --- | --- |
| Status, fresh image | `python3 $ORACLE_HOME/bin/crypto_provider.py status` | `Current cryptographic provider is: Legacy`; `libnnz19.so` = `libnnz_mes19.so`, `libnnzsrv19.so` = `libnnzsrv_mes19.so` (SHA-256 identical) | [q1-switch.txt](raw/q1-switch.txt) |
| Switch, DB and listener running | `python3 bin/crypto_provider.py next-generation` | rc 0, "Switching libnnz19.so to next-generation version. Switched successfully." (same for `libnnzsrv19.so`), "Backup already exists. Skipping backup."; `status` -> `Next Generation`; both files now SHA-256 identical to `libnnzosl19.so` / `libnnzoslsrv19.so` (11.6 MB instead of 5.0 MB) | q1-switch.txt |
| How | `ls -li`, `/proc/<pid>/maps` | files replaced (new inode), no relink; running PMON and listener keep the old library mapped as `(deleted)` | q1-switch.txt |
| New connection before restart | TCPS connect, no restart | mixed state: first handshake (old listener) TLS 1.2 ECDHE secp256r1, second handshake (newly started server process) TLS 1.3 X25519MLKEM768 | [pcap/19-ng-norestart.pcap](raw/pcap/19-ng-norestart.pcap) |
| Restart | `shutdown immediate` / `startup`, `lsnrctl stop/start` | PMON and listener map the new inode; all handshakes next-generation | q1-switch.txt |
| Back | `python3 bin/crypto_provider.py legacy` | rc 0, "Restoring libnnz19.so from backup. Restored successfully."; `status` -> `Legacy`, hashes back to the `_mes19` copies | q1-switch.txt |
| Shell variant, wrong argument | `sh bin/crypto_provider.sh status`; `crypto_provider.py foo` | same status line; `Invalid mode. Must be next-generation, legacy, or status`, rc 1 | q1-switch.txt |

Restart needed: yes - not for the switch itself, but processes started before it keep the old provider. Without
a restart of instance and listener the database runs with two providers at once.

### Questions 2 and 4 - TLS version and key-exchange group

| Release / provider | Server `sqlnet.ora` | Client `sqlnet.ora` | Result | Raw |
| --- | --- | --- | --- | --- |
| 19.33 legacy | - | - | TLS 1.2, `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384`, ECDHE secp256r1; client offers no TLS 1.3 (no supported_versions extension), groups secp521r1, secp384r1, secp256r1 and the twelve weak curves, no x25519 | [19-legacy-results.txt](raw/19-legacy-results.txt) |
| 19.33 legacy | `TLS_KEY_EXCHANGE_GROUPS=hybrid` | - | ignored: TLS 1.2, ECDHE secp256r1 | 19-legacy-results.txt |
| 19.33 legacy | `TLS_VERSION=1.3` | - | **fails**: `ORA-28865: SSL connection closed` (listener handshake TLS 1.2, server process refuses) | 19-legacy-results.txt |
| 19.33 legacy | `TLS_VERSION=1.3` | `TLS_VERSION=1.3` | **fails**: `ORA-12560: TNS:protocol adapter error`, no ClientHello sent | 19-legacy-results.txt |
| 19.33 next-gen | - (default) | - | TLS 1.3, `TLS_AES_256_GCM_SHA384`, **X25519MLKEM768** | [19-ng-results.txt](raw/19-ng-results.txt) |
| 19.33 next-gen | `hybrid` | - | X25519MLKEM768 | 19-ng-results.txt |
| 19.33 next-gen | `TLS_VERSION=1.3`, `hybrid` | - | X25519MLKEM768 | 19-ng-results.txt |
| 19.33 next-gen | `ml-kem` | - | HelloRetryRequest -> **MLKEM512** | 19-ng-results.txt |
| 19.33 next-gen | `ml-kem` | `ml-kem` | **MLKEM512** (client key share MLKEM512) | 19-ng-results.txt |
| 19.33 next-gen | - | `ec` | secp521r1 | 19-ng-results.txt |
| 19.33 next-gen | `hybrid` | `ec` | **fails**: `ORA-28860: Fatal SSL error` | 19-ng-results.txt |
| 19.33 next-gen | `TLS_VERSION=1.2` | - | TLS 1.2, `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384`, ECDHE secp521r1 | 19-ng-results.txt |
| 26ai 23.26.4 | - (default) | - | TLS 1.3, `TLS_AES_256_GCM_SHA384`, **X25519MLKEM768** | [26-results.txt](raw/26-results.txt) |
| 26ai 23.26.4 | `hybrid` | - | X25519MLKEM768 | 26-results.txt |
| 26ai 23.26.4 | `TLS_VERSION=1.3`, `hybrid` | - | X25519MLKEM768 | 26-results.txt |
| 26ai 23.26.4 | `ml-kem` | - | HelloRetryRequest -> **MLKEM512** | 26-results.txt |
| 26ai 23.26.4 | `ml-kem` | `ml-kem` | **MLKEM512** | 26-results.txt |
| 26ai 23.26.4 | - | `ec` | secp521r1 | 26-results.txt |
| 26ai 23.26.4 | `hybrid` | `ec` | **fails**: `ORA-28860: Fatal SSL error` | 26-results.txt |

Order of groups the client offers by default (19.33 next-gen and 23.26.4 identical): X25519MLKEM768,
SecP256r1MLKEM768, SecP384r1MLKEM1024, secp521r1, secp384r1, secp256r1, x25519, ffdhe8192 ... ffdhe2048, twelve
binary and small prime curves (code points 0x0001 - 0x0015), MLKEM512, MLKEM768, MLKEM1024; key share
X25519MLKEM768. `ec` alone: secp521r1, secp384r1, secp256r1, x25519, ffdhe8192 ... ffdhe2048. `ml-kem` alone:
MLKEM512 first.

Server side (openssl cross-check): both listeners accept each of X25519MLKEM768, SecP256r1MLKEM768,
SecP384r1MLKEM1024, MLKEM512, MLKEM768, MLKEM1024, X25519 and secp384r1 when the client offers only that group.
SecP384r1MLKEM1024 and MLKEM1024 are therefore usable, but no Oracle client setting tested here makes the Oracle
client prefer them.

`SYS_CONTEXT('USERENV', ...)`: 23.26.4 returns `tcps`, `TLS 1.3`, `TLS_AES_256_GCM_SHA384`. 19.33 returns
`tcps` and **empty** `TLS_VERSION` / `TLS_CIPHERSUITE` - with both providers, also on TLS 1.3 sessions. The
attributes are known (an unknown attribute raises `ORA-02003`, [q2-sys-context-19c.txt](raw/q2-sys-context-19c.txt)).
None of the attributes shows the group.

### Question 3 - 19.33 client with legacy provider against a next-generation server

Client container `pqc19cli` (legacy), server `pqc19` (next-generation), [q3-results.txt](raw/q3-results.txt):

| Server `sqlnet.ora` | Result |
| --- | --- |
| - (default `hybrid, ec, weak, ml-kem`) | connects, TLS 1.2, `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384`, **ECDHE secp521r1** |
| `TLS_KEY_EXCHANGE_GROUPS=hybrid` | connects, listener handshake ECDHE, server process **`TLS_RSA_WITH_AES_256_GCM_SHA384`** - RSA key transport, no ECDHE, no forward secrecy (two runs, same result) |
| `hybrid` + `TLS_ENABLE_WEAK_CIPHERS=FALSE` | connects, server process `TLS_DHE_RSA_WITH_AES_256_GCM_SHA384` (finite-field DHE) |
| `TLS_VERSION=1.3` | fails, `ORA-28860: Fatal SSL error` |

The Net Services Reference says "For TLS 1.2, ECDHE is always used"; with `hybrid` and a TLS 1.2 client the
19.33 server instead falls back to a non-ECDHE suite.

### Question 5 - ezTLS

| Release / provider | Transport | Configuration (server = client unless stated) | Result | Raw |
| --- | --- | --- | --- | --- |
| 19.33 legacy | TCP 1521 | `SQLNET.ENCRYPTION_*=REQUIRED`, `TYPES=(EZTLS, AES256)` | works without next-gen provider: TLS 1.2, `TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384`, ECDHE secp256r1; banner `TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384 Encryption service adapter` | 19-legacy-results.txt |
| 19.33 legacy | TCP 1521 | `TYPES=(EZTLS)` | same | 19-legacy-results.txt |
| 19.33 next-gen | TCP 1521 | `TYPES=(EZTLS, AES256)`, also with `TLS_KEY_EXCHANGE_GROUPS=hybrid` | TLS 1.3, `TLS_AES_256_GCM_SHA384`, **secp521r1** - client offers only secp521r1, secp384r1, secp256r1, x25519; banner `TLS_AES_256_GCM_SHA384 Encryption service adapter for Linux: Version 19.0.1.0.0 - Production` | 19-ng-results.txt |
| 26ai 23.26.4 | TCP 1521 | `TYPES=(EZTLS, AES256)`, `(EZTLS)`, `(EZTLS, AES256)` + `hybrid` | TLS 1.3, `TLS_AES_256_GCM_SHA384`, **secp521r1**, same four EC groups offered; banner `TLS_AES_256_GCM_SHA384 Encryption service adapter for Linux: Version 23.26.4.0.0 - Production` | 26-results.txt, [26b-results.txt](raw/26b-results.txt) |
| 26ai 23.26.4 | TCP 1521 | NNE only, `TYPES=(AES256)` (comparison) | banner `AES256 Encryption service adapter`; pcap not kept (contains the O5LOGON exchange) | 26-results.txt |
| all three | TCPS 2484, client without wallet | `EZTLS=TRUE` (server: + `TLS_CLIENT_AUTHENTICATION=OPTIONAL`) | connects; group as for normal TCPS (19.33 legacy ECDHE secp256r1, next-gen and 23.26.4 X25519MLKEM768) | all |
| all three | TCPS, client without wallet | `EZTLS=ON` | connects, same as `TRUE` | all |
| 23.26.4 | TCPS, client without wallet | `EZTLS=FALSE` or no `EZTLS` | `ORA-29024: Certificate validation failure` (19.33 without `EZTLS` the same) | 26b-results.txt, 19-*-results.txt |
| 23.26.4 | TCPS | `EZTLS=BOGUS` | `ORA-12560: Database communication protocol error.`, no handshake | 26b-results.txt |

Side effect: with `SQLNET.ENCRYPTION_SERVER=REQUIRED` and `SQLNET.ENCRYPTION_TYPES_SERVER=(EZTLS)` (no NNE
algorithm) in the server `sqlnet.ora`, local bequeath logons (`sqlplus / as sysdba`) fail with `TNS-12650: No
common encryption or data integrity algorithm` (23.26.4, alert log).

### Questions 6 and 7 - AES-128 defaults at rest (19.33)

[q6-q7-results.txt](raw/q6-q7-results.txt), [q7-datapump-master.txt](raw/q7-datapump-master.txt), script
[raw/03_tde_defaults.sh](raw/03_tde_defaults.sh):

| Test | Command | Result |
| --- | --- | --- |
| Spelling without underscore | `ALTER SYSTEM SET TABLESPACE_ENCRYPTION_DEFAULT_ALGORITHM = 'AES256' SCOPE=MEMORY` | `ORA-02065: illegal option for ALTER SYSTEM` |
| Spelling with underscore | `ALTER SYSTEM SET "_TABLESPACE_ENCRYPTION_DEFAULT_ALGORITHM" = 'AES256' SCOPE=MEMORY` | `System altered.`; `X$KSPPI` knows only `_tablespace_encryption_default_algorithm` (default `AES128`) and `tablespace_encryption` (`MANUAL_ENABLE`) |
| Default without parameter | `CREATE TABLESPACE pqc_ts_default ... ENCRYPTION ENCRYPT` in PQCPDB1 | `ENCRYPTIONALG = AES128` |
| With parameter (set in CDB$ROOT, `SCOPE=BOTH`) | `CREATE TABLESPACE pqc_ts_param ... ENCRYPTION ENCRYPT` in PQCPDB1 | `ENCRYPTIONALG = AES256` |
| Explicit algorithm wins | `... ENCRYPTION USING 'AES128' ENCRYPT` with the parameter at AES256 | `AES128` |
| Query from oracle-19c.md | `V$ENCRYPTED_TABLESPACES` join `V$TABLESPACE` on `TS#` and `CON_ID` | runs in PQCPDB1 (after `ALTER SESSION SET CONTAINER`), three rows as above; not run in CDB$ROOT |
| RMAN | `V$RMAN_ENCRYPTION_ALGORITHMS`; `SHOW ENCRYPTION ALGORITHM` | AES128 `IS_DEFAULT=YES`, AES192 and AES256 `NO`, none `RESTORE_ONLY`; `CONFIGURE ENCRYPTION ALGORITHM 'AES128'; # default` |
| Data Pump | `expdp ... ENCRYPTION=ALL` without `ENCRYPTION_ALGORITHM`, keystore open, `KEEP_MASTER=YES` | master table: `ENCRYPTION_ALGORITHM = AES128`, `ENCRYPTION_MODE = TRANSPARENT`; dump file header item 22 (`KU$_DFHDR_ENCRYPTION_MODE`) = 5 (transparent) - the header has no algorithm item |

<!-- markdownlint-restore -->

## Follow-up run (2026-12-10)

Same setup and scripts, new throwaway containers. `tls_probe.sh -L` writes the parameters into the `listener.ora`
(the variants file has an optional seventh field). Raw: [26c-results.txt](raw/26c-results.txt),
[q6-q7-results-26.txt](raw/q6-q7-results-26.txt), [q6-results-26-tablespaces.txt](raw/q6-results-26-tablespaces.txt),
[q8-results.txt](raw/q8-results.txt).

<!-- markdownlint-disable MD013 MD060 -->

### Key-exchange group in `listener.ora`, single group names, connect string (26ai Free 23.26.4)

| `listener.ora` | Server `sqlnet.ora` | Client | Result |
| --- | --- | --- | --- |
| `ml-kem` | - | - | first handshake (listener) HelloRetryRequest -> MLKEM512, second (server process) X25519MLKEM768 - confirms that the first handshake follows `listener.ora` and the second the server `sqlnet.ora` |
| `ml-kem` | `ml-kem` | - | both handshakes HelloRetryRequest -> MLKEM512 |
| `hybrid` | `hybrid` | `ec` | fails at the listener (`ORA-28860`), one ClientHello, no ServerHello |
| - | - | `TLS_KEY_EXCHANGE_GROUPS=SecP384r1MLKEM1024` | `ORA-12560: Database communication protocol error.`, no ClientHello - single group names are not accepted |
| - | - | `TLS_KEY_EXCHANGE_GROUPS=MLKEM1024` | same, `ORA-12560` |
| - | - | `ml-kem,hybrid` | MLKEM512 |
| - | - | `hybrid,ml-kem` | X25519MLKEM768 |
| - | - | connect string `(SECURITY=(TLS_KEY_EXCHANGE_GROUPS=ml-kem))` | MLKEM512 - the connect-string form works |

Consequence: with the documented values (`ec`, `weak`, `ml-kem`, `hybrid`) in any order or place, the Oracle client
never selects ML-KEM-1024 or SecP384r1MLKEM1024. The listener accepts both when a client offers only them (openssl
cross-check above), so only a client that prefers them gets them; JDBC thin was not tested.

### TLS 1.2 client against a `hybrid` server (26ai Free 23.26.4)

Client and server 23.26.4, client `TLS_VERSION=1.2`:

| Server `sqlnet.ora` | Result (second handshake) |
| --- | --- |
| - | TLS 1.2, `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384`, ECDHE secp521r1 |
| `hybrid` (two runs) | TLS 1.2, `TLS_DHE_RSA_WITH_AES_256_GCM_SHA384` - finite-field DHE, not ECDHE |
| `hybrid` + `TLS_ENABLE_WEAK_CIPHERS=FALSE` | same, DHE |

On 26ai `hybrid` also removes ECDHE from TLS 1.2, but the fallback is DHE (forward secrecy kept), not RSA key
transport as on 19.33. `SYS_CONTEXT` shows it: `TLS 1.2`, `TLS_DHE_RSA_WITH_AES_256_GCM_SHA384`.

### TDE, RMAN and Data Pump defaults (26ai Free 23.26.4)

| Test | Result |
| --- | --- |
| Parameter names in `X$KSPPI` | `tablespace_encryption_default_algorithm` = AES256 and `tablespace_encryption_default_cipher_mode` = XTS (both documented, without underscore) |
| Spelling | without underscore `System altered.`; `"_TABLESPACE_ENCRYPTION_DEFAULT_ALGORITHM"` -> `ORA-02065` - the opposite of 19.33 |
| New tablespace `ENCRYPTION ENCRYPT` in FREEPDB1 | AES256, `CIPHERMODE` XTS |
| `ENCRYPTION USING 'AES128'` | AES128, XTS |
| Parameter at AES192 | AES192, **CFB** - XTS only for AES128 / AES256 |
| RMAN | `V$RMAN_ENCRYPTION_ALGORITHMS`: AES128/192/256 CFB and AES128/256 XTS; default (`IS_DEFAULT=YES`) **AES256 CFB**; `CONFIGURE ENCRYPTION ALGORITHM 'AES256'; # default` |
| Data Pump `ENCRYPTION=ALL` | not testable on Free: `ORA-00439: feature not enabled: Dump File Encryption` |

### 19.33 next-generation client against a 19.33 legacy server

Client container `pqc19cli` switched with `crypto_provider.py next-generation`, server `pqc19` with the legacy
provider (image default), no server TLS parameters ([q8-results.txt](raw/q8-results.txt)):

| Client `sqlnet.ora` | Result |
| --- | --- |
| - | connects; client offers TLS 1.3 and 1.2 with an X25519MLKEM768 key share, server answers TLS 1.2 `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384`, ECDHE secp256r1 |
| `TLS_KEY_EXCHANGE_GROUPS=hybrid` | fails, `ORA-28860: Fatal SSL error` - the client allows no EC group, a TLS 1.2 server has nothing to agree on |
| `TLS_VERSION=1.3` | fails, `ORA-28860` |

Unlike the server side (a `hybrid` server still lets TLS 1.2 clients in), a `hybrid` client does not fall back.

Free has no OMF in the PDB: `CREATE TABLESPACE ... DATAFILE SIZE` without a path fails with `ORA-02236`; the
tablespaces were created with an explicit file name. Key material in the raw output (`ENCRYPTEDKEY`,
`MASTERKEYID`) is masked.

<!-- markdownlint-restore -->

## Not tested

- EE 23.26.4 (only Free available), JDBC thin and other drivers, ML-DSA certificates, FIPS mode
- Data Pump encryption default in 26ai (Free: feature not enabled)
