# Mail draft - Free 23.26.4.0 container image

Status: sent by Stefan on 2026-11-30 to Gerald Venzl; Martin Bach's address bounced, asked via LinkedIn.
Answers 2026-12-01: Gerald - the registry images have no PM, open an issue on oracle/docker-images or propose a
fix; Martin - both versions give a working database, the end effect should be identical. Follow-up to Martin sent
2026-12-01 (text at the end, commands tested, see `06-build-origin.md`). Martin, 2026-12-01: if Gerald
suggests an issue, open one - no answer on how he tested.
Every statement below is backed by a file in this folder (see `README.md`). The character set finding
(`04-characterset.md`) is left out of the mail on purpose. The long version with the reproduction commands is in
the git history (commit `6660645`).

Subject: Free 23.26.4.0 container image - empty data directory no longer creates a database?

---

Hi Gerald, hi Martin,

I asked Chris Saxon about this at UKOUG; he wasn't aware of it either, so I'm checking with you directly.

With `container-registry.oracle.com/database/free:23.26.4.0` (= `latest`), the Full image seems to handle an empty
data directory differently from 23.26.3.0. Is that intended?

What I observe (arm64, compared against 23.26.3.0):

1. An empty mounted `oradata` directory gets the extracted prebuilt database (`startPrebuilt.sh`). No new database
   is created, so `/opt/oracle/scripts/setup` never runs. The registry page still says an empty directory "starts
   a new database setup" and that setup scripts run in that case.
2. A failing startup script now stops the container with exit 1. The log gives no reason.
3. The create path seems to have lost its inputs. `FREE_Database.dbc` is missing, so `runOracle.sh` on an empty
   directory fails with DBT-10508. With `ORACLE_SID` other than `FREE`, the container exits before DBCA.

Evidence and reproduction: <https://github.com/oehrlis/oradba-labs/tree/main/docs/evidence/free-23-26-4>

My questions:

- Is the prebuilt-only behaviour the intended design from 23.26.4 on? If so, will the registry page be updated?
- Is there still a supported way to create a fresh database in the Full image, with setup scripts, own SID and
  CDB character set? Or is that path going away?

For my labs I'm staying on 23.26.3.0 for now and would like to know which direction to plan for.

I'm not sure whether you two are the right contacts for this, or whether I should rather open an issue on GitHub
(oracle/docker-images) - just let me know what you prefer.

Thanks and best regards,
Stefan

## Follow-up to Martin, 2026-12-01

```text
Hi Martin,

Thanks for trying it. You're right, both give you a working database. The difference shows up as soon as you use the documented hooks:

1. Setup scripts. With an empty mounted data directory, 23.26.3 creates a new database and runs /opt/oracle/scripts/setup. 23.26.4 extracts the prebuilt database, and the setup scripts never run. The log only says "Expanding prebuilt database files.", nothing about the skipped setup. My lab configuration depends on exactly this: the setup scripts create the PDB, users, schemas and audit policies once. On 23.26.4 I get a running but unconfigured database. The same applies to anyone who configures their database there (CI, testcontainers, labs).

   mkdir -p o s && chmod 777 o && echo 'echo SETUP-RAN' > s/01_marker.sh
   docker run -d --name f -e ORACLE_PWD=Welcome_1 -v $PWD/o:/opt/oracle/oradata -v $PWD/s:/opt/oracle/scripts/setup container-registry.oracle.com/database/free:23.26.4.0
   sleep 180; docker logs f | grep -E 'Expanding|SETUP-RAN|DATABASE IS READY'

   With 23.26.3.0 you see SETUP-RAN, with 23.26.4.0 you don't. In 2024 the maintainers confirmed in oracle/docker-images #2590 that a mount gives you a fresh database with setup scripts. That is the case that changed.

2. Startup scripts. A failing startup script now stops the container with exit 1, and the log gives no reason. 23.26.3 logged the error and kept running.

How did you handle the data directory in your tests: inside the container, a named volume, or a bind mount of an empty host directory? Without a mount and with a named volume, both versions end up with the prebuilt database, so they look the same. Only the empty bind mount behaves differently.

Gerald suggested opening an issue on oracle/docker-images. I'm fine either way: we can continue by mail, or I open the issue with the full evidence and we discuss it there. Whatever you prefer.

Cheers,
Stefan
```
