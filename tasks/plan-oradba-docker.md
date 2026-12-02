# Plan: Image-Repo oradba-docker (labs-M1)

Stand 2026-12-02, Session oradba-labs-1. Status: **Entwurf zur Freigabe - noch nichts gebaut.**
Grundlage: `docs/setup-contract.md`, `~/notes/prompts/lab-architecture.md` (M1, E1, E8-E10), sechs Leseauftraege
(Legacy-Repos, Oracle-Images, AutoUpgrade-Engine, OraDBA, oradba-ansible/oci-labs/cpu-patch-tests, AutoUpgrade
und ARM laut Oracle-Doku).

## Entschieden (Stefan, 2026-12-02)

- Name `oradba-docker`, GitHub public, Apache-2.0, Images privat
- Nur **EE oder SE2, 19c und 26ai**, je mit definiertem RU/MRP/CSPU-Stand. Free baut Oracle, wir nutzen es
- Binaries nur per **AutoUpgrade** ueber `odb_autoupgrade`. Base-Release: langfristig immer Gold Image,
  kurzfristig ein klar definierter, einfacher Workaround, den auch andere beim Nachbauen machen koennen
- **Von aussen wie die Oracle-Images** (Docker und Podman); Unterschied nur eigene RU/MRP/CSPU-Staende (auch ARM)
  und OraDBA-Tools fuer die Bash
- **Reuse ueber Plattformen**: dieselben Skripte fuer Docker-Image, OCI-Host und Ansible-VM; bestehende
  OraDBA-Skripte nutzen oder erweitern statt neu bauen; Skripte nach OraDBA-Standard
- Lebenszyklus wie vorgeschlagen (unten), automatisches `datapatch` nach Image-Wechsel ist Kernziel
- DB-Erstellung: A (`.dbt` ohne Seed) oder D (Seed-Template **oder RMAN-Backup**, als neue DB geklont)
- OL9, erstes Image 19c, CI vorerst nur Lint, zuerst arm64
- Registry: kein Forgejo; OCIR im ACE-Tenant oder ghcr, kurzfristig ohne Kosten
- MOS-Zugang: 1Password Vault `Secrets`, Item `Oracle-MOS`
- Autonomie: Repo anlegen, Commit, Push, Tag - ja, nach Freigabe dieses Plans

## Befund - was es schon gibt

<!-- markdownlint-disable MD013 MD060 -->
| Baustein | Wo | Stand | Fuer den Container |
| --- | --- | --- | --- |
| Home per AutoUpgrade (`au_run.sh ... -patch -mode download/create_home`, Keystore, Pin, Verify, Gold Image) | `odb_autoupgrade` v0.6.1 | in oradba-ansible (`oracle_home_create`) genutzt | direkt; laut Design ist die Engine-CLI die Schnittstelle fuer Rollen **und** Dockerfiles |
| DB start/stop (`oradba_dbctl.sh`, Timeout + abort), Listener (`oradba_lsnrctl.sh`) | `oradba` 1.1.3 | auf OCI ueber systemd im Einsatz | direkt; Luecke: Instanz in MOUNTED wird nicht behandelt |
| DB-Erstellung `oradba_dbca.sh` (Response-Templates je Release) | `oradba` | nur Seed (`General_Purpose.dbc`), Passwoerter als CLI-Argument | erweitern |
| DBCA in oci-labs (`db19_engineering`, `oracle_db_native`) | `oci-labs` | inline Jinja, Seed; TODO dort: auf oradba-Templates umstellen | Quelle fuer Parameter, nicht fuer Code |
| `datapatch -prereq`-Klassifizierung, Home-Switch, Rollback | `oci-labs` `verify.yml`, `oradba-ansible` | inline Ansible | Logik als Shell nach oradba holen |
| `.dbt` ohne Seed, Templates mit Platzhaltern, Clone aus Vorlage | `oradba_init` (eingefroren) | alt | Templates als Startpunkt |
| Oracle-Container-Schnittstelle (`runOracle.sh`, Marker, Locks, Hooks, Healthcheck) | Oracle-Images | Referenz | nachbilden |
| RMAN-Duplicate als neue DB, RU-Abgleich beim Start, Hooks, Healthcheck mit Exit-Code | - | fehlt ueberall | neu |
<!-- markdownlint-restore -->

Gemessen (oci-labs, x86): `create_home` mit Gold Image 20 min, ab eigenem Gold Image 3.5 min; DBCA mit Seed
33 min (dominiert durch datapatch in CDB$ROOT, PDB$SEED, PDB); Home ca. 10 GB. Ohne Seed und im Container:
nichts gemessen.

## Base-Release und ARM (Oracle-Doku, 2026-12-02)

- AutoUpgrade laedt bei **19c die Base-Release nie selbst**; Gold Images ueber OUA nur `LINUX.X64`
- **ARM 19c**: Base `LINUX.ARM64_1919000_db_home.zip` (19.19) oeffentlich auf OTN, SHA256 bekannt; RU/OJVM/DPBP
  und CSPU per AutoUpgrade (`platform=ARM.X64`, `gold_image=NO`); MRP nur x86. cpu-patch-tests hat ARM-Profile
  (`2026-11_db19_arm.profile`) - nur Download, nie ein ARM-Home gebaut
- **26ai EE/SE2 fuer ARM**: offiziell seit 23.7 unterstuetzt, Download des db_home-Zips nicht gefunden
  (vermutlich eDelivery/MOS) - mit MOS-Zugang pruefen
- **SE2 auf ARM**: nicht belegt
- OL9: AutoUpgrade setzt `ru_apply=yes` (RU per `runInstaller -applyRU`) als Default - passt

**Workaround kurzfristig (Vorschlag):** wer das Image baut, legt das Base-Zip einmal in `software/` (gitignored);
`make build` prueft Name und SHA256 aus `config/<release>/base.env` und nennt bei Fehlen die Download-Seite. Alles
Weitere (RU, Patches) holt AutoUpgrade. x86 spaeter: Gold Image, kein Zip. Eigene Gold Images (cpu-patch-tests:
3.5 min statt 13) als Beschleuniger, optional aus orarepo.

## Architektur - wer macht was

```text
odb_autoupgrade   Home bauen (alle Plattformen)      bestehend, erweitern: ARM-Profil, Build-Modus ohne TTY
oradba            DB-Lebenszyklus (alle Plattformen)  bestehend, erweitern: dbca .dbt, Clone aus RMAN,
                                                      datapatch/RU-Abgleich, Status mit Exit-Code
oradba-docker     nur Container-Glue                 neu: Dockerfile, runOracle.sh (Oracle-Schnittstelle ->
                                                      oradba-Aufrufe), Locks, Marker, Hooks, Signale, Healthcheck
oradba-ansible    ruft spaeter dieselben oradba-Skripte (DB-Create-Rolle statt inline Jinja) - nicht M1
```

Erweiterungen in `oradba` (neue Minor-Version, Release-Tarball, im Image per sha256 gepinnt):

<!-- markdownlint-disable MD013 MD060 -->
| Neu/erweitert | Zweck | Nutzer |
| --- | --- | --- |
| `oradba_dbca.sh --template-type dbt\|seed\|clone`, Templates je Release (`.dbt` aus oradba_init), Komponenten-Profil | Create ohne Seed, mit Seed, oder aus RMAN-Backup | Container, OCI, Ansible |
| `oradba_dbclone.sh` (RMAN `DUPLICATE ... TO <neue SID> BACKUP LOCATION`) | Variante D mit Backup | Container, OCI |
| `oradba_datapatch.sh --check\|--apply` (Home `opatch lspatches` gegen `DBA_REGISTRY_SQLPATCH`, `datapatch -prereq`-Klassifizierung aus oci-labs) | RU-Abgleich, datapatch nach Image- oder Home-Wechsel | Container (Start), Ansible (Home-Switch) |
| `oradba_dbctl.sh status --check` mit Exit-Codes wie Oracle (0 ok, 2 nicht RW, 3 sqlplus, 5 mounted); MOUNTED-Fall bei start | Healthcheck, Monitoring | Container, OCI |
| Passwoerter per Datei/stdin statt Argument (`--password-file`, `/run/secrets`) | argv ist in `ps` sichtbar | alle |
<!-- markdownlint-restore -->

`oradba-docker` selbst (duenn):

```text
database/
  Dockerfile                  # base (OL9 + preinstall) -> builder (odb_autoupgrade: download, create_home,
                              #   uniaud_on, slim) -> final (Home, oradba + Extension, Runtime)
  config/19/<ru>.env          # RU, Patch-Liste (CSPU/MRP/OJVM/DPBP), Plattform, Base-Zip + SHA256, AU-Profil
  runtime/                    # Oracle-Namen, OraDBA-Header und -Logging
    runOracle.sh              # Einstieg: Preflight, Lock, leer -> create, sonst start + datapatch, Hooks, trap
    runUserScripts.sh         # Hooks mit Abbruch und Skriptname
    checkDBLockStatus.sh      # Lock-Kette, Probe = oradba_dbctl.sh status --check
    setPassword.sh
Makefile                      # build, push, test (base19 aus oradba-labs), lint
software/                     # gitignored, Base-Zip fuer ARM 19c
```

## Build-Stufen - nichts vom Bau im finalen Image (Stefan, 2026-12-02)

<!-- markdownlint-disable MD013 MD060 -->
| Stufe | Inhalt | Ins finale Image |
| --- | --- | --- |
| `base` | OL9 + preinstall-RPM, User/Gruppen 54321, Verzeichnisse | ja (Grundlage von `final`) |
| `builder` (FROM base) | Java 11, expect, gettext, unzip, `odb_autoupgrade` (Tarball, sha256), `autoupgrade.jar`, MOS-Keystore, Download-Ordner, Base-Zip; `create_home`, Relink `uniaud_on`, Slim (`.patch_storage`, Backups, Doku nach Flavor) | **nein** - nur das fertige Home und `oraInventory` per `COPY --from=builder` |
| `final` (FROM base) | Home, Inventory, `root.sh`, Runtime-Skripte, oradba (Tarball, sha256), rlwrap | - |
<!-- markdownlint-restore -->

- MOS-Zugang nur als BuildKit-Secret (`RUN --mount=type=secret`), Keystore in einem `tmpfs`-Mount desselben `RUN` -
  nie in einem Layer, auch nicht im Builder-Cache
- Download-Ordner als `RUN --mount=type=cache`: Patches werden zwischen Builds wiederverwendet, ohne Layer
- Base-Zip per `RUN --mount=type=bind` aus `software/`, nicht per `COPY` (sonst liegt es im Builder-Layer)
- Datapatch beim Start braucht nur `$ORACLE_HOME/OPatch/datapatch` - AutoUpgrade bleibt im Builder
- **Reuse-Nebenprodukt:** optionales Target `make goldimage` exportiert aus dem Builder ein Gold Image
  (`au_goldimage.sh`, ab eigenem Gold Image 3.5 min statt 13 laut cpu-patch-tests) - nutzbar fuer OCI-Hosts und
  Ansible-VMs und als schnellere Quelle fuer den naechsten Image-Build. Ablage konfigurierbar: lokales
  Verzeichnis oder ein beliebiger Bucket (orarepo oder ein eigener, Ziel/PAR nur in lokaler Konfiguration, nie im
  public Repo); gleiche Quelle auch fuer das Base-Zip
- Pruefung: `docker history` und ein Lauf im finalen Image (`which java expect`, kein `autoupgrade.jar`, kein
  Keystore, kein Zip) gehoeren in `make test`

## Schnittstelle nach aussen (= Oracle-Image)

- Daten `/opt/oracle/oradata` (UID 54321), Hooks `/opt/oracle/scripts/{setup,startup}` und
  `/docker-entrypoint-initdb.d/*`, Konfig `oradata/dbconfig/<SID>`, Marker `.<SID>.created`, Locks wie EE
- Env: `ORACLE_SID` (ORCLCDB), `ORACLE_PDB` (ORCLPDB1), `ORACLE_PWD` bzw. `/run/secrets/oracle_pwd`,
  `ORACLE_CHARACTERSET`, `ENABLE_ARCHIVELOG`, `ENABLE_FORCE_LOGGING`, `ENABLE_TCPS`, `INIT_SGA_SIZE`/`INIT_PGA_SIZE`,
  `ORACLE_EDITION`; **neu** `AUTO_DATAPATCH`, `DB_TEMPLATE` (dbt|seed|clone), `DB_COMPONENTS`, `HOOK_ERROR`
- `ORACLE_BASE=/opt/oracle` (OraDBA-Prefix `/opt/oracle/local/oradba` - OraDBA unterstuetzt den Prefix)
- Ports 1521 (5500 optional), `CMD` ohne `ENTRYPOINT`, Labels mit RU/Patch-Stand und
  `org.opencontainers.image.version`
- Podman: mit `--format docker` bauen (Healthcheck), rootless mit `--userns keep-id:uid=54321` dokumentieren

## Lebenszyklus (freigegeben 2026-12-02)

Grundsatz: Ablauf, Log-Zeilen, Marker und Exit-Codes wie Oracle EE 19c; die Arbeit machen die oradba-Skripte.

- **Create** (leer): Preflight -> `create_lck` -> Listener -> `oradba_dbca.sh` (Seed oder Backup unter
  `/opt/oracle/templates` vorhanden -> seed/clone, sonst dbt) -> Nacharbeit wie Oracle (`local_listener`,
  `SAVE STATE`, `OPS$oracle`, tnsnames) -> Konfig nach `dbconfig/<SID>` -> Probe gruen -> `.<SID>.created` ->
  `setup/`-Hooks -> Lock-Tausch. Fehler: `DATABASE SETUP WAS NOT SUCCESSFUL!` mit Grund, Exit != 0, Teil-DB bleibt
  stehen (pruefbar), naechster Start bricht mit Hinweis ab
- **Start** (Marker da): Symlinks, Listener, `oradba_dbctl.sh start -p`, `oradba_datapatch.sh --apply` wenn
  `AUTO_DATAPATCH=true` (Default; unbekannter Wert = Fehler; Major-Wechsel = Abbruch), `startup/`-Hooks,
  `DATABASE IS READY TO USE!`, `tail -f alert.log`
- **Hooks**: wie Oracle (`*.sh`/`*.sql`, Sortierung, `/ as sysdba`), erster Fehler bricht ab mit Skript und
  Exit-Code (`HOOK_ERROR=stop|continue`, Default stop)
- **Stop**: SIGTERM -> `oradba_dbctl.sh stop` + Listener; `stop_grace_period: 2m` dokumentieren; `db_stop`/`db_start`
  mit `.nochk` fuer Wartung ohne Container-Ende
- **Monitor**: Lock-Kette wie EE, Probe `oradba_dbctl.sh status --check`; Intervall 30 s, start-period 30 min;
  Log-Praefix `ORADBA:` plus die Oracle-Zeilen, auf die `labctl.sh` wartet; `flock` statt `lock.py`

## DB-Erstellung: Groesse gegen Dauer

Betrifft nur den ersten Start eines leeren Datenverzeichnisses und die Image-Groesse; Restart und `make reset`
sind unabhaengig.

<!-- markdownlint-disable MD013 MD060 -->
| Variante | Image | Erster Start | RU-Konsistenz |
| --- | --- | --- | --- |
| A `.dbt` ohne Seed, Komponenten-Profil | nur Home | lang, Profil `minimal` deutlich kuerzer - messen | immer passend |
| D1 Seed-Template (`make seed` je RU, gemountet unter `/opt/oracle/templates`) | nur Home | kurz | passend, wenn am selben RU erzeugt; sonst datapatch |
| D2 RMAN-Backup (`make seed` als Backup), `DUPLICATE` als neue SID | nur Home | kurz | wie D1 |
<!-- markdownlint-restore -->

Default A; D1/D2 waehlt `runOracle.sh`, wenn unter `/opt/oracle/templates` etwas liegt. Kein Seed im Image.

## Funde Phase 1 - odb_autoupgrade v0.6.1 (2026-12-02, OL9 arm64 Container)

Gehoeren als Patch-Release nach odb_autoupgrade (Phase 3); im Spike nur in der entpackten Kopie umgangen.

1. `au_keystore.sh --create` kann nicht funktionieren: `lib/au_env.sh:708` laesst `global.keystore` weg, wenn kein
   `-mode download` gesetzt ist - `-load_password` hat keinen Mode, AutoUpgrade bricht mit "global.keystore
   configuration parameter is required" ab. Kein Test fuer `-load_password`
2. Das `expect`-Muster `-re {^MOS>\s*$}` (`bin/au_keystore.sh:270`, `:372`) passt nie: `^` verankert in expect am
   Pufferanfang, vor dem Prompt steht "...successfully created". Folge: Timeout nach 120 s
2b. Ebenso das Auto-Login-Muster `-re {Select auto-login mode.*\[(YES|NO|SHARED)\].*}` (`:287`, `:384`): der
   Prompt lautet "... [YES|NO|SHARED]:" (alle drei Werte in einer Klammer), Muster passt nie -> Timeout
3. Mit `-v` (expect `log_user 1`) stehen die Eingaben im Log - die AutoUpgrade-Konsole echot sie, auch das
   Keystore-Passwort. Gilt ebenso fuer das MOS-Passwort. `-v` darf die Eingaben nicht zeigen
4. Stille Voraussetzung `unzip`: `au_update_jar.sh:158` liest das Manifest mit `unzip -p ... 2>/dev/null || true`
   und meldet ohne unzip faelschlich "not an AutoUpgrade JAR"
5. Nur Java 8/11 erlaubt; OL9 installiert standardmaessig 17 - Image installiert `java-11-openjdk-headless`
6. `AUTOUPGRADE_BASE` aus dem Env wird ignoriert (aus dem Skriptpfad abgeleitet) - WARN, Pfade daher einzeln
   (`AU_KEYSTORE`, `AU_DOWNLOAD_FOLDER`, `AU_LOG_DIR`)

7. `create_home` verlangt zusaetzlich `zip` (AutoUpgrade-Vorpruefung "Validating Utility Availability")
8. Wiederaufnahme: liegt im `global_log_dir` ein abgebrochener Job, nimmt AutoUpgrade ihn wieder auf statt neu zu
   installieren - im Build ein frisches Log-Verzeichnis je Lauf (oder `-clear_recovery_data`)
9. Auto-Login-Keystore ist hostgebunden: Keystore und Download im selben `RUN` (passt zum tmpfs-Plan)
10. `au_keystore.sh --check` ohne `mkstore` (kein Home im Builder) = Exit 2 "PKEY unverified"
11. `-mode download` prueft die OS-Gruppen aus `home_settings` - Gruppen muessen vor dem Download existieren

## Ergebnis Phase 1 (2026-12-02, Docker Desktop arm64)

<!-- markdownlint-disable MD013 MD060 -->
| Schritt | Ergebnis |
| --- | --- |
| AutoUpgrade-Download `ARM.X64`, `gold_image=NO` | **gruen**, 1.5 min, 2.1 GB: RU 19.33 (`p39915792`), OJVM 19.33 (`p39803650`), OPatch 12.2.0.1.56, DPBP 19.33 (`p40057600`), **CSPU 19.33.0.0.261117 (`p40245657`) - CSPU gibt es fuer ARM** |
| Base-Zip `LINUX.ARM64_1919000_db_home.zip` | OTN, 2'415'583'176 Bytes, SHA256 bestaetigt; per Bind-Mount in den `download_folder` |
| `create_home` 19c EE auf **OL9** | **rot**: der 19.19-ARM-Installer braucht `libnsl.so.2`, auf OL9 aarch64 liefert kein Paket diese Version (`libnsl2` 2.0.0 = `libnsl.so.3`); `oracle-database-preinstall-19c` fuer OL9 aarch64 nicht verfuegbar |
| `create_home` 19c EE auf **OL8** | **gruen**: 7.6 min inkl. OS-Setup, preinstall-RPM vorhanden, `orainstRoot.sh`/`root.sh` ok; Home 8.0 GB (davon `.patch_storage` 2.1 GB); `opatch lspatches`: RU, OJVM, DPBP, CSPU-Fixes; `sqlplus -v` 19.33.0.0.0; Unified Auditing **aus** (Relink `uniaud_on` als eigener Build-Schritt) |
<!-- markdownlint-restore -->

Folge: **19c braucht OL8** (Oracle-Basis 19c ARM: OL 8.6 + UEK7; wie cpu-patch-tests und oci-labs). OL9 bleibt fuer
26ai. Entschieden Stefan 2026-12-02.

## Ergebnis Schritt 2 - Repo und erstes Image (2026-12-02)

- Repo github.com/oehrlis/oradba-docker (public, Apache-2.0, aitk), `4d244df` .. `ec29f3a`
- `make build RU=19.33 EDITION=EE` gruen: Builder-RUN 8.9 min (`create_home` 8.7 min, `uniaud_on` 7 s),
  Slim 8.1 -> 5.9 GB;
  Image `oradba/database:19.33-ee` 10.2 GB (Layer: OS 307 MB, preinstall 347 MB, Home 6.23 GB)
- `make test` 17/17: RU/OJVM in lspatches, Unified Auditing pure, root.sh, kein Java/expect/Engine/Keystore/Zip;
  gcc bleibt als Abhaengigkeit des preinstall-RPM
- Engine-Pin auf das veroeffentlichte Release-Asset (lokale `dist/`-Kopie weicht ab, an odb_autoupgrade gemeldet)
- Offen fuer M2: Runtime (wartet auf oradba-Release), Engine-Fix-Release, base19, OCIR, Tag v0.1.0

## Phasen (nach Freigabe)

1. **Machbarkeit 19c ARM** (ohne Repo): AutoUpgrade `-mode download --dry-run` gegen MOS mit `ARM.X64`
   (RU/CSPU/OJVM/DPBP vorhanden?), 26ai-ARM-Home vorhanden?, dann ein `create_home` 19c ARM auf OL9 in einem
   Wegwerf-Container mit dem OTN-Base-Zip - Dauer und Groesse messen
2. **oradba erweitern** (eigener Worktree, Branch `feat/db-lifecycle`): `oradba_dbca.sh` dbt + Profile,
   `oradba_datapatch.sh`, `status --check`, Passwort-Datei; bats-Tests; Release als Minor
3. **odb_autoupgrade**: ARM-Profil, Build ohne TTY (Keystore aus BuildKit-Secret), ggf. Patch-Release
4. **oradba-docker anlegen**: Repo-Geruest, Dockerfile, Runtime, Makefile, Lint-CI; erstes Image 19c EE arm64
5. **Gruener Lauf**: `base19` in oradba-labs auf dem Image (Neubau, Neustart, reset, verify), Create-Dauer A
   messen; Image-Wechsel RU n -> n+1 auf denselben Daten mit automatischem datapatch
6. Push in die Registry, Tag v0.1.0; Setup-Vertrag und `lab-architecture.md` (E1) nachfuehren
7. Danach: `oradba_dbclone.sh` (D2), 26ai, amd64/multi-platform, SE2, Gold Image x86

## Entscheide dritte Runde (Stefan, 2026-12-02)

- EE und SE2: ein Build-Ablauf, Edition als Build-Argument an AutoUpgrade (`home_settings.edition`)
- Lebenszyklus-Bausteine in **oradba-Core**, in einer eigenen oradba-Session: Startauftrag
  `~/notes/prompts/oradba-db-lifecycle.md` (vorher aufraeumen, PR #235 mergen, ab main weiter)
- `ORACLE_HOME` fester Pfad wie Oracle (`/opt/oracle/product/19c/dbhome_1`), RU nur in Label und `opatch`
- Registry OCIR im ACE-Tenant (Namespace/Region nur lokal, nie im public Repo)
- Komponenten-Profil konfigurierbar: Default per Build-Argument, zur Laufzeit ueberschreibbar
- `base19` in oradba-labs wird auf das neue Image umgestellt
- Phase 1 (Machbarkeit 19c ARM) laeuft parallel hier: AutoUpgrade `--dry-run` gegen MOS mit `Oracle-MOS`,
  dann `create_home` im Wegwerf-Container mit dem OTN-Base-Zip (Download durch Stefan, Lizenzbestaetigung)
