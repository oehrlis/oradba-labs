# Open work - oradba-labs

Nur offene Tasks. Erledigtes steht im CHANGELOG, in `docs/architecture.md` und in der git-History.

## Jetzt

- Kein Sprint offen. Sprint KW49 (Ziel 1, ein Setup fuer alle Basis-Images) abgeschlossen am 2026-12-01, Ergebnis
  im CHANGELOG und in `tasks/state-2026-12-01.md`. Naechster Sprint: Image-Repo oradba-docker (labs-M1) gegen
  `docs/setup-contract.md` bauen - Tasks unter Milestones und Backlog
- Free 23.26.4 bleibt aussen vor, bis oradba-docker ein eigenes Image baut (labs-M2): ein leeres Bind-Verzeichnis
  bekommt die Prebuilt-DB, `setup/` laeuft nie (Belege `docs/evidence/free-23-26-4/`, gemeldet als
  oracle/docker-images#3161). Fuer einen spaeteren Wechsel gilt: keine eigene SID, CDB bleibt AL32UTF8
  (Zeichensatz nur je PDB), Startup-Hooks idempotent und mit Exit 0

## Wartet

- [ ] Issue oracle/docker-images#3161 verfolgen: Rueckfragen beantworten, bei einem Fix den Lab-Pin (23.26.3.0)
  pruefen [P3]
- [ ] audit26: Image erst nach dem Purge-Test von ora-db-audit-eng umstellen, auf dessen Zeichen (lab.env +
  rebuild; danach wiederholt ora-db-audit-eng `sql/tst_dmlddl_aud.sh`) [P2] [wartet: ora-db-audit-eng]
  - Stand 2026-12-01: dort seit 2026-11-23 kein Commit, Billing- und Purge-Test offen; audit26 laeuft auf
    `oracle-free-labs` (23.26.3 + OraDBA) - gleiche DB-Version, der Rebuild ist fuer den Sprint nicht noetig
- [x] seclab neu erstellen - db19 und db26 laufen wieder (db26 am 2026-11-30 von oci-labs-ef neu erzeugt, TCPS
  nachgewiesen)
- [x] seclab: Weak-States der privesc-Demo - geklaert 2026-12-01: die Demo setzt sie selbst beim Konsumenten
  (`talks/talks/oracle-privesc/demos/stage.sh weak`, `requires: seclab`); vor dem naechsten Talk dort neu aufbauen

## audit26 - Rest der Migration aus ora-db-audit-eng (labs-M3)

- [x] App-Simulator als Service in `labs/audit26` (2026-12-01): `labs/audit26/app/`, Profil `app`
  (`COMPOSE_PROFILES=app`), Netz `172.28.0.0/24`, classic fest `172.28.0.21`; auf forensics getestet. Im echten
  audit26 erst mit dem Rebuild (Netzwechsel erzeugt den DB-Container neu, Daten bleiben)
- [x] Alte Setup-Schritte 20-35 eingeordnet (`tasks/plan-audit26-migration.md`) - Entscheid Stefan 2026-12-01:
  App-Accounts ins Lab (ja), Konzeptteil zum Konsumenten (Backlog), Wallet-Zugangsdaten (35) beim Konsumenten
- [x] audit26: Setup-Hook `17_create_app_users_auditpdb1.sh` + `common/scripts/create_app_users.sql` (2026-12-01):
  vier App-User, Rollen `R_DB_CONN`/`R_<SCHEMA>_RD/_RW/_BATCH` (Grants dynamisch), Profil `P_LAB_APP`, Passwort
  `LAB_APP_PWD`. Getestet auf forensics/FXPDB1 (zweimal, Logins, DML ja, DDL ORA-01031); im audit26-Hook erst mit
  dem Rebuild - bis dahin fehlt `LAB_APP_PWD` im lokalen lab.env, `make up LAB=audit26` ergaenzt es und erzeugt
  den Container neu (Daten bleiben)
- [ ] `ora-db-audit-eng/lab` abloesen (Makefile `lab-*` auf `make ... LAB=audit26`, `lab/` per `git rm`,
  CHANGELOG `Removed`), Migrationstabelle in `~/notes/prompts/lab-architecture.md` nachfuehren [P2]
  [wartet: ora-db-audit-eng] - erst nach dem Konzeptteil und dem Purge-Test dort; aus Sprint KW49 verschoben

## Milestones

- [x] Image-Repo oradba-docker anlegen (labs-M1, 2026-12-02): github.com/oehrlis/oradba-docker (public),
  19c EE arm64 RU 19.33 + CSPU als Home-Image gruen (`ec29f3a`, `make test` 17/17); Plan
  `tasks/plan-oradba-docker.md`
- [ ] base19 auf `oradba/database:19.33-ee` umstellen, sobald die Runtime steht (labs-M2, due 2026-12-18)
  [wartet: oradba] [P1]
- [ ] Lab-Images auf oradba-docker umstellen, Free bleibt Oracle-Image, Version pinnen (labs-M2) [P2]
  - Entscheid Stefan 2026-11-23: bis dahin bleiben `trivadis/ora_db` und `oracle-free-labs`; die alten aehnlichen
    Image-Repos werden spaeter abgeloest oder ueberfuehrt
- [ ] Docker named volumes + Podman (labs-M5) [P3]

## Entra ID OAuth (docs/entra-oauth.md, seclab db26)

- [ ] Entra ID P2-Testversion im Lab-Tenant aktivieren, Gruppen-Zuweisung auf App Role plus Conditional Access
  (MFA nur fuer die DB-App) testen - die Testversion laeuft 30 Tage, an einen PoC-Termin koppeln wenn bekannt [P2]
  (due: 2026-12-16)
- [ ] Toad unter Windows mit Instant Client 23.4+ und `AZURE_INTERACTIVE` (nativ, ohne Token-Datei) - macOS ist
  gemessen (Evidence 23: nur Token-Datei, Wine) - im Kunden-PoC (AVD) oder auf einer Windows-VM [P3]
- [ ] Entra Key-Cache-Dauer ohne Neustart: Entra im Container sperren und ueber Stunden pruefen, wann ein Login mit
  gueltigem Token scheitert (Evidence 27: Ausfall ueberlebt, PDB-Neustart nicht) [P3]
- [ ] `APPLICATION_ID` in `UNIFIED_AUDIT_TRAIL` mit dem naechsten 26ai-RU-Image pruefen (fehlt in 23.26.3) [P3]
- [ ] Entra auf seclab db19 dauerhaft: TCPS-Mechanismus fuer das trivadis-Image (vorab klaeren) und Audit-Werte
  gegen 26ai - Login selbst ist belegt (Evidence 28, temporaerer Listener) [P3]
- [ ] Entra-Lab-Setup als idempotentes Skript (`--dry-run`/`--delete`/`--yes`), Start `tasks/plan-entra-setup-script.md`
  (Objekte, Ziel, Abnahme; Vorlage `docs/evidence/entra-oauth-2026-12/raw/entra-setup-oneoff.sh`) [P3] (due: 2027-01-15)

## Backlog

- [ ] Lauf gegen Oracle-EE 26ai (`enterprise_ru:23.26.4.0`, `19.33.0.0`): nur amd64 (geprueft 2026-11-30), auf dem Mac
  nur `enterprise:19.19.0.0` arm64. Entscheid Stefan 2026-11-30: naechster Sprint baut eigene Images, Reihenfolge
  1) Free, 2) eigene EE (oradba-docker), 3) Oracle-EE - dieser Lauf erst danach, ggf. auf einem OCI-Host [P3]
- [x] dict26, forensics an base26 angeglichen (2026-12-01, `e4a8fc8`): Healthcheck-Override, forensics auf Free
  23.26.3 + `01_drop_default_pdbs.sql`; snapshot und up/verify gruen. dict19/forensics19 erst bei einem Wechsel auf
  Oracle-Images
- [ ] oradba-docker (labs-M1) gegen `docs/setup-contract.md` bauen: nur EE/SE2 (Free bleibt Oracle), sperrbewusster
  Healthcheck wie EE, 19c mit `uniaud_on`, `ENABLE_ARCHIVELOG`, Details im Plan [P2]
- [ ] Rollen-Abschnitt in hold-my-beer, talks, oradba, ora-db-audit-eng (nach DOAG) [P2]
- [ ] Datenbank-VM auf OCI mit oci-labs + oradba-ansible (Architektur-Entscheid 12, Variante b) [P2]
- [ ] Host-Platte: 88 % / 53 GB frei (gemessen 2026-12-01; seclab 21 GB, audit26 11 GB), vorher 92 % / 37 GB;
  `~/oradba-labs-data/audit26` bleibt bis zum Purge-Test von ora-db-audit-eng [P3]
- [ ] ora-db-audit-eng: Konzeptteil als Demo-Setup auf audit26 bauen [P2] [wartet: ora-db-audit-eng]
  - Was: ODB-Konzept-Rollen (Teil von Schritt 20), `C##ODB_DBA1/2` (24), `C##ODB_AUDIT1/2` (25), ODB-Policies
    anlegen und aktivieren (30, 31), Schema ODBDBA (32), Kontext `ODB_AUDIT_CTX` + `AUDIT CONTEXT` (33, 34)
  - Wo: Repo ora-db-audit-eng, in `sql/` (Policy-SQL ist dort schon die einzige Quelle), Kopfzeile
    `requires: audit26`; ausgefuehrt in einer ora-db-audit-eng-Session, nicht hier
  - Wie: ein Setup-Skript, das gegen `audit26-db26` laeuft (docker exec, SID-Fallback wie `labctl.sh`), mit
    Cleanup-Gegenstueck (NOAUDIT zu jedem AUDIT, DROP); alternativ `make reset LAB=audit26` als Cleanup
  - Wann: nach dem Purge- und DS$ADMIN-Test dort und nachdem Hook 17 (App-Accounts) im Lab ist; vor
    "`ora-db-audit-eng/lab` abloesen" - das haengt daran
  - Uebergabe: Task in `~/notes` mit Praefix `ora-db-audit-eng:` (forge remind zeigt ihn dort)
- [ ] Archiver-Stillstand im Betrieb bleibt healthy: der Healthcheck liest nur `v$database.open_mode`, eine
  suspendierte Instanz meldet READ WRITE - nur `make verify` (FRA-WARN) zeigt es [P3]
