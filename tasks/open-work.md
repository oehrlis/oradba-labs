# Open work - oradba-labs

Nur offene Tasks. Erledigtes steht im CHANGELOG, in `docs/architecture.md` und in der git-History.

## Jetzt

- [ ] Sprint KW49 (bis Do 2026-12-03): ein Setup fuer Free 23.26.3 und EE - Vertrag `docs/setup-contract.md`,
  26ai-Labs auf dem Image-Weg `setup/` + `startup/`, EE-Lauf `enterprise_ru:23.26.4.0` [P1]
  - Entscheid Stefan 2026-11-30: der dokumentierte Weg `setup/` + `startup/` bleibt, Labs auf Free 23.26.3 und EE.
    Free 23.26.4 erfuellt den Vertrag nicht (`setup/` laeuft nie), erst mit oradba-docker (labs-M2). Mechanismus
    "Setup einmal aus `startup/`" war gebaut und auf 23.26.4 beim ersten Start gruen, beim Neustart nicht -
    verworfen, nicht committet. Plan `tasks/plan-setup-mechanism.md`. Commits auf main, audit26 nur Config
  - Stand 2026-11-30 abends: Vertrag `docs/setup-contract.md` gepusht. Free 23.26.3: base26 + dv26 gruen (Rebuild,
    Neustart, Reset). Offizielles EE `enterprise:19.19.0.0` (arm64): base26 gruen ausser Unified Auditing Pure Mode
    (19c Mixed Mode, Image-Sache). Unterwegs behoben: ORA-12721 durch Image-Healthcheck waehrend DBCA, SID auf EE
    (`ora_pmon_`), Standard-PDB ORCLPDB1. Offen im Sprint: oradba-docker gegen den Vertrag (Papier), Park
  - Entscheid Stefan 2026-11-30: kein Oracle-EE-26ai-Lauf in KW49 (Backlog). Offener Punkt mit Gewicht: Free
    23.26.4 - Antwort Gerald / Martin abwarten (Wartet), bis dahin bleiben die Labs auf 23.26.3
  - Entscheid Stefan 2026-11-28: umstellen. Randbedingungen aus den Belegen: keine eigene SID, CDB bleibt AL32UTF8
    (nur PDB-Konvertierung), Startup-Hooks muessen idempotent sein und mit Exit 0 enden
  - `container-registry.oracle.com/database/free:23.26.4.0` (= `latest`) bringt kein dbca-Template mehr
    (`FREE_Database.dbc` fehlt, 23.26.3.0 hat es), nur `prebuilt-oradata.tar.gz`. `startPrebuilt.sh` entpackt es
    in das leere Bind-Verzeichnis, `setup/` laeuft nie; `runOracle.sh` direkt (compose `command:`) scheitert mit
    DBT-10508. Getestet 2026-11-23 auf leerem seclab-db26, zurueckgenommen. Kein anderer 23.26.4-Tag ausser `-lite`
  - Die Registry-Doku beschreibt das Gegenteil: "An empty host directory hides the prebuilt database at
    /opt/oracle/oradata and starts a new database setup" und "Setup scripts ... run when an empty data directory
    causes a new database setup". Keine Release Notes, im Image fehlen README.md und Dockerfile - vermutlich
    fehlerhafter Build (Stand 2026-11-23, durch die Belege widerlegt: gewollter Umbau)
  - Optionen vor dem Entscheid: Setup-Schritte als idempotente Startup-Hooks auf der Prebuilt-DB (Umbau der
    Lab-Mechanik, Architektur-Entscheid 8) - oder bei 23.26.3 bleiben, bis oradba-docker ein eigenes Image baut
    (labs-M2)
  - Danach umstellen: base26, audit26 (nach dem Purge-Test), seclab beim Neuaufbau; 19c bleibt `trivadis/ora_db`
  - Stand 2026-11-25 (Belege `docs/evidence/free-23-26-4/`, Gate erledigt): kein fehlerhafter Build, sondern ein
    gewollter Umbau mit unvollstaendiger Doku. `startPrebuilt.sh` und `configurePrebuiltPdb.sh` sind neu ("Since:
    September, 2026"), die Prebuilt-DB liegt als tar.gz im Image. `ORACLE_CHARACTERSET` konvertiert nur noch
    `FREEPDB1` per `INTERNAL_CONVERT`, `CDB$ROOT` bleibt AL32UTF8. Ein fehlerhaftes Startup-Skript beendet den
    Container. Der Create-Pfad hat kein Template mehr, bei SID != FREE fehlt auch das Response-Template.
    Registry-Doku und GitHub (oracle/docker-images) beschreiben noch 23.26.3. Groessendifferenz: dnf-Cache 0.67
    GB und Seed-Dateien 0.39 GB komprimiert - die Vermutung "1.6 GB = Seed" ist widerlegt
  - Fuer den Entscheid: Startup-Hooks auf der Prebuilt-DB muessen idempotent sein **und** fehlerfrei enden (sonst
    stoppt der Container). Ein anderer Zeichensatz (z.B. dict-Labs) geht nur auf PDB-Ebene, die CDB bleibt AL32UTF8
  - Stand 2026-11-26 (Laufzeit-Tests t1-t6, arm64, alle 10 Laeufe durch): alles aus dem Gate bestaetigt.
    Leeres Bind-Verzeichnis: 23.26.4 entpackt in 31 s, nur `startup/` laeuft (23.26.3: dbca 112 s, `setup/` +
    `startup/`). `ORACLE_CHARACTERSET=WE8MSWIN1252`: CDB AL32UTF8, nur `FREEPDB1` konvertiert - geht, kein
    ORA-12712. Fehlerhaftes Startup-SQL: 23.26.4 Exit 1 ohne Begruendung im Log, 23.26.3 laeuft weiter.
    `runOracle.sh` direkt: DBT-10508. **Neu:** `ORACLE_SID` != FREE startet gar nicht (`RELINK_BINARY_FILE` und
    `CONFIG_RSP` im Image nicht gesetzt, Abbruch vor dbca) - eigene SID gibt es auf 23.26.4 nicht

## Wartet

- [x] Antwort Gerald Venzl zum Free-Image 23.26.4 - kam 2026-12-01: kein PM fuer die Registry-Images, Issue auf
  GitHub (oracle/docker-images) oder Fix vorschlagen. Rueckfrage von Stefan: werden die Registry-Images 1:1 aus
  den oeffentlichen Build-Files gebaut? (Befund: 23.26.4 = OL9 + `startPrebuilt.sh`, Repo = OL8 + 23.26.2-RPM)
- [x] Free 23.26.4 - Build-Review A-E verifiziert (2026-12-01), Ergebnis
  `docs/evidence/free-23-26-4/06-build-origin.md`:
  Registry-Images nicht 1:1 aus `main`; Prebuilt-Logik byte-gleich mit dem offenen PR #3144 (ohne Review), der
  auch die DBCA-Templates loescht; strikte Startup-Hooks in keiner oeffentlichen Quelle. Probebau (D) nicht noetig
- [ ] Free 23.26.4 auf oracle/docker-images melden: neues Issue (Verweis #2590, #2644, PR #3144) oder
  Review-Kommentar in PR #3144 - Entscheid Stefan nach den Antworten von Oracle [P2]
- [ ] Antwort Martin Bach auf die Rueckfrage vom 2026-12-01 (wie getestet: ohne Mount, Volume, Bind-Mount?
  Mail oder Issue?) und Gerald auf die 1:1-Frage [P2]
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
  CHANGELOG `Removed`), Migrationstabelle in `~/notes/prompts/lab-architecture.md` nachfuehren [P2] (due: 2026-12-04)

## Milestones

- [ ] Image-Repo oradba-docker anlegen (labs-M1) - gibt es noch nicht; Task in `~/notes/areas/oci-labs.md` [P1]
- [ ] Lab-Images auf oradba-docker umstellen, Free-Version pinnen (labs-M2) [P2]
  - Entscheid Stefan 2026-11-23: bis dahin bleiben `trivadis/ora_db` und `oracle-free-labs`; die alten aehnlichen
    Image-Repos werden spaeter abgeloest oder ueberfuehrt
- [ ] Docker named volumes + Podman (labs-M5) [P3]

## Entra ID OAuth (docs/entra-oauth.md, seclab db26)

- [ ] Entra ID P2-Testversion im Lab-Tenant aktivieren, Gruppen-Zuweisung auf App Role plus Conditional Access
  (MFA nur fuer die DB-App) testen - die Testversion laeuft 30 Tage, an einen PoC-Termin koppeln wenn bekannt [P2]
  (due: 2026-12-16)
- [ ] SQL Developer Desktop 26.2 mit Thick-Treiber im Detail testen: welcher Lauf hat funktioniert (Alias
  `SECLAB_ENTRA` mit SECURITY-Teil oder `SECLAB_ENTRA_OCI` + Token-Parameter in `sqlnet.ora`), Start aus Terminal
  mit `TNS_ADMIN`, Treiber-Nachweis (`SYS_CONTEXT('USERENV','CLIENT_DRIVER')`), JDBC-Provider-JARs nicht im Pfad;
  Ergebnis Evidence Zeile 22 und Client-Matrix [P2] (due: 2026-12-04)
- [ ] Toad unter Windows mit Instant Client 23.x/26ai und Token-Parametern in `sqlnet.ora` (OCI wie SQL*Plus,
  Evidence 16/22) - im Kunden-PoC (AVD) oder auf einer Windows-VM [P3]
- [ ] Key-Cache und Entra-Ausfall: nach einem Login ausgehend 443 im Container sperren, neue Logins mit gueltigem
  Token, Dauer bis zum Fehler messen - Evidence-Zeile 22 [P2] (due: 2026-12-09)
- [ ] `APPLICATION_ID` in `UNIFIED_AUDIT_TRAIL` mit dem naechsten 26ai-RU-Image pruefen (fehlt in 23.26.3) [P3]
- [ ] Entra auf seclab db19 (19.27): TCPS (trivadis-Image ohne configTcps.sh - Mechanismus vorab klaeren),
  Parameter, Mapping, Audit-Werte gegen 26ai - fuer 19c-Kunden und Talks [P3]
- [ ] Entra-Lab-Setup als idempotentes Skript (`--dry-run`/`--delete`/`--yes`), Start `tasks/plan-entra-setup-script.md`
  (Objekte, Ziel, Abnahme; Vorlage `docs/evidence/entra-oauth-2026-12/raw/entra-setup-oneoff.sh`) [P3] (due: 2027-01-15)

## Backlog

- [ ] Lauf gegen Oracle-EE 26ai (`enterprise_ru:23.26.4.0`, `19.33.0.0`): nur amd64 (geprueft 2026-11-30), auf dem Mac
  nur `enterprise:19.19.0.0` arm64. Entscheid Stefan 2026-11-30: naechster Sprint baut eigene Images, Reihenfolge
  1) Free, 2) eigene EE (oradba-docker), 3) Oracle-EE - dieser Lauf erst danach, ggf. auf einem OCI-Host [P3]
- [x] dict26, forensics an base26 angeglichen (2026-12-01, `e4a8fc8`): Healthcheck-Override, forensics auf Free
  23.26.3 + `01_drop_default_pdbs.sql`; snapshot und up/verify gruen. dict19/forensics19 erst bei einem Wechsel auf
  Oracle-Images
- [ ] oradba-docker (labs-M1) gegen `docs/setup-contract.md` bauen: Create-Pfad auch fuer Free, sperrbewusster
  Healthcheck wie EE, 19c mit `uniaud_on`, `ENABLE_ARCHIVELOG` auch fuer Prebuilt/Seed [P2]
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
