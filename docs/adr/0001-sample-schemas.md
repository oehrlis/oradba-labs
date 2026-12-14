# ADR 0001 - Oracle Sample Schemas as the lab standard

- Status: accepted (2026-12-14), implementation in progress
- Deciders: Stefan Oehrli
- Related: `architecture.md` (E15), `common/scripts/create_hr.sql`, `common/scripts/create_hr_sec.sql`

## Context

Every lab needs data to demonstrate security features (auditing, masking, redaction, VPD, Data Safe discovery,
Database Vault). Today the labs carry three home-grown sets:

- `SCOTT` (`create_scott.sql`) - classic, tiny, no sensitive columns
- `TVD_HR` and `TVD_HR_SEC` (`create_tvd_hr.sql`) - a private fork of the HR sample from the Trivadis days, 640
  lines of copied DDL that nobody maintains against upstream
- ad-hoc demo accounts in single demo scripts

The result: each lab reproduces its own data, exercises differ between labs, and the private fork drifts away from
the Oracle sample that readers of the documentation know. Oracle publishes maintained Sample Schemas
(`HR`, `CO`, `SH`, ...) as a public repository, `oracle-samples/db-sample-schemas`.

## Decision

1. **Oracle Sample Schemas are the standard** in all labs: `HR` first, `CO` and `SH` where a use case needs them
   (retail / sales volume). A lab that needs data uses these before it invents a schema.
2. **`SCOTT` stays only for quick tests** (smoke tests, one-line demos). No new use case builds on it.
3. **Own data only as an overlay on `HR`**: schema `HR_SEC` holds synthetic sensitive columns, a tenant column and
   the user / role skeleton, and references `HR` tables. It never copies the sample DDL.
4. **`TVD_HR` / `TVD_HR_SEC` are phased out** (migration below), then `create_tvd_hr.sql` is removed.
5. **The samples are pinned** to a release tag (`SAMPLE_SCHEMAS_TAG`), fetched into a local checkout outside the
   repository; the repository contains no copy of the sample code.
6. **Layout of the scripts**: `create_hr.sql` (install from the checkout, idempotent), `create_hr_sec.sql`
   (overlay framework); use cases fill the overlay one by one.

## Consequences

- Positive: documentation, blog posts and talks refer to the same `HR` the audience knows; upstream fixes and the
  23ai / 26ai adaptations arrive by raising the pin; 640 lines of forked DDL leave the repository.
- Positive: one data model for all labs makes demos and tests portable between labs.
- Negative: labs depend on an external checkout (offline use needs it prepared once); a tag bump can change data
  and therefore demo output - the pin and a changelog line per bump mitigate this.
- Negative: the upstream `HR` has no sensitive columns, `HR_SEC` must supply them (synthetic data only, never real
  personal data, no customer data).
- `verify.sh` of each lab expects `HR` (replaces `TVD_HR`) in the account list.

## Pinning

- Variable `SAMPLE_SCHEMAS_TAG`, default placeholder `v23.3` - **pin to be confirmed** against the release list of
  `oracle-samples/db-sample-schemas` when the checkout is first prepared (no network access when this ADR was
  written).
- The checkout is a tagged working copy, read-only mounted into the container (path variable
  `SAMPLE_SCHEMAS_DIR`, container default `/opt/oracle/common/samples/db-sample-schemas`).
- A bump is one commit: new tag, lab run, CHANGELOG line.

## Licence

- The Oracle Sample Schemas repository is, to the best of current knowledge, published under the Universal
  Permissive License v 1.0 (the same as the headers of `create_scott.sql` and `create_tvd_hr.sql`). **TBD: check
  the `LICENSE` file of the pinned tag before the first use.**
- Nothing from the samples is copied into this repository; only the installer call and the overlay (Apache 2.0, the
  repository licence) are tracked here.

## Migration TVD_HR -> HR

1. Add `create_hr.sql`; labs gain an HR setup file next to the existing `*_create_tvd_hr_*.sql`
   (both exist for one release - old exercises keep working).
2. Exercises and demos that reference `TVD_HR` / `TVD_HR_SEC` are changed to `HR` / `HR_SEC` one by one; table and
   column names are the standard HR names (`EMPLOYEES`, `DEPARTMENTS`, `JOBS`, ...). TBD per demo: the columns that
   `TVD_HR` extended (check against `create_tvd_hr.sql`) move into `HR_SEC`.
3. Switch `verify.sh` of each lab from `TVD_HR` to `HR`.
4. Remove `create_tvd_hr.sql` and the `*_create_tvd_hr_*.sql` setup files; CHANGELOG entry under Removed with the
   last commit that had them.

## Open points

- Exact installer arguments of the pinned tag (`hr_install.sql`) - TBD, see the header of `create_hr.sql`.
- Whether `CO` and `SH` get their own `create_*.sql` in this step - no, on demand per lab.
- Use cases for `HR_SEC` (Data Safe discovery / masking, redaction, VPD / RAS / Deep Data Security, CMU / Entra /
  OUD users and groups) are separate tasks.
