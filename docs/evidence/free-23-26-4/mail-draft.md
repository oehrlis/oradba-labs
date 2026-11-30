# Mail draft - Free 23.26.4.0 container image

Status: sent by Stefan on 2026-11-30 to Gerald Venzl; Martin Bach's address bounced, asked via LinkedIn.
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
