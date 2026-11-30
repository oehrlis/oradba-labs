# Plan - one setup for all base images (sprint KW49, goal 1)

Brief: `~/notes/prompts/sprint-2026-kw49.md`. Evidence: `docs/evidence/free-23-26-4/`. Rule: `~/.claude/rules/labs.md`.
Status: decided 2026-11-30 (Stefan), in progress. Contract: `docs/setup-contract.md`.

## Decision 2026-11-30

- The labs stay on the documented image path: the image creates the database, `setup/` customizes it once,
  `startup/` runs on every start. Labs run on Free 23.26.3 and the EE images
- Free 23.26.4 does not fulfil the contract (empty dir -> prebuilt database, `setup/` never runs, create path
  broken); not used until oradba-docker (labs-M2). Question to Oracle sent 2026-11-30 (`mail-draft.md`)
- Discarded: mechanism "run setup once from the first startup hook" - built, green on the first start on 23.26.4,
  failed on the restart; not committed. Reason for the decision: stay on the documented contract, no own layer
- commits on `main`, push after every green step, no tag; audit26: configuration only, data untouched
- EE: Stefan logs in with an Auth Token (SSO password returns "Auth failed"); without arm64 build EE stays on paper
- Decision 2026-11-30 (later): no Oracle EE 26ai run in this sprint - next sprint builds own images, order 1) Free,
  2) own EE (oradba-docker), 3) Oracle EE. Open concern: Free 23.26.4 (answer from Oracle pending)

## Steps

1. [x] `docs/setup-contract.md`: what a base image must deliver, images against it, oradba-docker on paper
2. [x] base26 on plain `container-registry.oracle.com/database/free:23.26.3.0` (one line in `lab.env`), rebuild,
   verify green incl. `LABPDB1:SCOTT,TVD_HR`; restart green
3. [x] `lab.env.example` of base26, dv26, audit26: plain Free 23.26.3.0 instead of `oracle-free-labs`
4. [x] dv26 rebuild + verify; audit26 only the example (data untouched until the purge-test signal)
   - found on the way: ORA-12721 in DBCA from the image healthcheck - fixed with a healthcheck override (Stefan)
5. [x] EE: base26 with `enterprise:19.19.0.0` (arm64) - image, version, memory; green except Unified
   Auditing pure mode (19c). `enterprise_ru:23.26.4.0` / `19.33.0.0` are amd64 only -> backlog
6. [ ] CHANGELOG, `architecture.md` (E8 points to the contract), open-work, `make check`, commit, push
