# DMS migration: full load + CDC (Issue #9)

**Date:** 2026-12-09 · **Layer:** `infra/target/dms`. `make target-up` applies it after edge when legacy is up; `DMS=0` skips it. · **Status:** built and tested offline. The live run hasn't happened yet, so every measured value below is still `[MEASURE]`.

## Run order
1. **`make legacy-up target-up`.** Target Wiki.js boots once on the empty RDS, in setup mode, and creates its schema. The dms layer is created with the task stopped.
2. **`make migrate-start`.** Prepares RDS and runs the full load:
   - parks Wiki.js (autoscaling min 0, desired 0)
   - runs `wikijs-migrate MODE=prepare` on RDS
   - tests both endpoints from the replication instance
   - starts the task (`reload-target` on later runs, so each run is a fresh full load)
   - waits for the full load to finish and CDC to start running, then prints the load time
3. **`make verify-data`.** Compares legacy and RDS, table by table: row count, plus a checksum of every row (md5 of `row::text`, sorted). It also prints the page count, and fails on any difference.
4. **`make cdc-lag`.** Appends a marker comment to the content of the lowest-id page on legacy. A watcher task polls RDS every 100 ms; the lag is RDS `clock_timestamp()` minus legacy `clock_timestamp()`.
5. **`make migrate-status`.** Shows:
   - task status and full-load progress
   - table states
   - validation state
   - this task's `CDCLatencySource` and `CDCLatencyTarget` (CloudWatch, max over the latest minute)
   - whether Wiki.js is parked
6. **`make migrate-stop`.** Hands RDS back to Wiki.js:
   - stops the task
   - runs `MODE=finalize`: restores NOT NULL, syncs sequences, sets offline mode, disables the DMS login
   - restarts Wiki.js at the compute layer's `min_tasks`

For the cutover (#10, ADR-002), a write freeze on legacy and a `make cdc-lag` go between steps 5 and 6. The probe's edit is a drain barrier: once it is visible on RDS, every earlier commit is there too, because DMS applies changes in commit order.

## Design
| Piece | Choice | Why |
|---|---|---|
| Replication instance | `dms.t3.small` running DMS 3.6.1: single-AZ, not public, in the private-data subnets with the network layer's `dms` SG; 20 GB | The smallest class orderable in us-west-2: `describe-orderable-replication-instances` returns nothing for `dms.t3.micro`. Costs $0.036/hr plus about $0.003/hr for storage |
| Source endpoint | Legacy Postgres over peering with `sslmode=require`, reading the login from legacy's `dms` secret (it now holds host and port too); `CaptureDDLs=false`; `test_decoding` | Legacy's server cert is self-signed, so the connection is encrypted but not verified. The `dms` role isn't a superuser, so it can't create the DDL event triggers |
| Target endpoint | RDS with `verify-full`, pinned to the RDS CA (an `aws_dms_certificate` built from the data layer's `db_ca_cert`). Login `dms` from the secret `wikijs/dms/target`. `AfterConnectScript = SET session_replication_role = replica` | Foreign-key checks are off in DMS's sessions, because the full load runs tables in parallel and in any order |
| Secrets access | Role `wikijs-dms-secrets`, trusting `dms.us-west-2.amazonaws.com` (condition `aws:SourceAccount`); `GetSecretValue` on the two endpoint secrets only | Neither endpoint has a password in Terraform state. The target password is an ephemeral, write-only value |
| Task | `full-load-and-cdc` on every table in `public` except `brute` and `sessions`. Limited LOB mode at 128 KB, with `FailTasksOnLobTruncation`. Validation on; `STOP_TASK` on data, truncation and table errors. Control tables in schema `awsdms`; logs in `dms-tasks-wikijs` (7 days) | A migration has to be exact: no row skipped, no LOB cut short |
| `wikijs-migrate` task | One-off Fargate task on the mirrored Wiki.js image, running `node -e migrate-task.js` with the image's `pg` driver. App subnets, app SG. Modes: `prepare`, `finalize`, `counts`, `watch` | Same pattern as `db-bootstrap` (#7). It makes no AWS calls; ECS injects the master and DMS secrets. The task carries the SQL from `scripts/*.sql` byte for byte, which the tftest checks |
| Legacy-side SQL | `scripts/legacy-sql.sh`: SSM Run Command, then `docker compose exec db psql` on the host | No SSH, no new port |

**The `dms` login on RDS:**
- Prepare creates it, or resets its password, using the secret's value.
- It is a member of `wikijs`, the owner of every Wiki.js table, so it can insert, update and delete in them.
- It is a member of `rds_superuser`, because on RDS only that role may `SET session_replication_role`.
- It has `USAGE, CREATE` on `awsdms`.
- Finalize sets it to `NOLOGIN`, so it only works while a migration runs.

## Deviations from the backlog text (all five accepted by Jason, 2026-12-09)
1. **`dms.t3.small`, not `dms.t3.micro`.** Micro can't be ordered in us-west-2. The ADR-001 cost row is updated (DMS ≈ $0.04/hr; total ≈ $0.23–0.26/hr).
2. **`DO_NOTHING` plus one `TRUNCATE`, not `TRUNCATE_BEFORE_LOAD`.** DMS truncates table by table, and Postgres refuses to truncate a table that another table's foreign key references. Instead, `migrate-prepare.sql` empties every table in `public` in a single `TRUNCATE ... RESTART IDENTITY`, and the task uses `DO_NOTHING`. The effect is the same: the tables Wiki.js created, with their keys, defaults and sequences, are kept and emptied.
3. **NOT NULL is lifted on LOB columns during the migration.** In limited LOB mode, DMS inserts each row with its LOBs empty, then updates them. So Wiki.js's `NOT NULL` columns of type text, json, jsonb, xml and bytea (outside primary keys) would reject the insert. Prepare records and drops those constraints, and finalize restores them; finalize fails, naming the column, if a NULL is left. Seen in the local emulation, not yet live.
4. **`brute` and `sessions` are left out.** They are runtime tables that libraries create at a normal boot, not through Wiki.js's migrations. They don't exist on RDS yet, because Wiki.js has only run there in setup mode, and `brute` has no primary key for CDC. Leaving them out drops login rate-limit counters and active sessions, so users log in again after the cutover. `verify-data` leaves out the same two.
5. **The `dms` login on RDS is a member of `rds_superuser`.** Without it, DMS can't turn off FK checks. The login is closed by `migrate-stop`, and its password lives only in Secrets Manager.

## Offline mode and sequences
- DMS replaces `settings` with legacy's copy, where `offline` is false. Finalize upserts `offline = {"v": true}` (spike decision (a)). Tasks pick it up when `migrate-stop` restarts them. `verify-data` ignores that row.
- DMS doesn't carry sequence values. `sync-sequences.sql` sets every sequence owned by a `public` column so its next value is one past the column's maximum. That covers serial and identity columns, including the mixed-case tables such as `"pageHistory"` and `"assetFolders"`.

## Tested offline (`make test`)
- **`tests/migrate_sql_test.sh` (7 cases, Docker, Postgres 16.16).** Uses the real Wiki.js 2.5.315 schema and synthetic TechHealth data, with large LOBs and self-referencing rows. A DMS emulator loads in reverse table order, with FK checks off and LOBs NULL first. Cases:
  - prepare
  - counts and checksums match after the load
  - a changed LOB or a missing row is caught
  - finalize
  - sequence sync
  - finalize refuses a leftover NULL
  - prepare refuses a DB with no tables

  It runs as a non-superuser master, as on RDS. CI sets `REQUIRE_DOCKER=1`, so it never silently skips.
- **`tests/migrate_task.test.js` (11).** Every mode against a fake `pg`, with a refusal without a CA. Also run once by hand against Postgres over verified TLS with the real driver: a wrong CA was refused.
- **`tests/migrate_scripts_test.sh` (15).** start, status, stop, verify-data, legacy-sql and cdc-lag against fake `terraform` and `aws`. Covers parking and restoring Wiki.js, failed endpoint tests, task failure reasons, mismatches, no CDC datapoints yet, and a legacy with no pages.
- **`infra/target/dms/tests/dms.tftest.hcl` (7).** Instance, endpoints, secrets role, task settings and mappings, the migrate task definition. Mutation-checked.

## Open until the live run
- Whether DMS accepts legacy's non-superuser source login (REPLICATION + `pg_read_all_data`) with `CaptureDDLs=false`, and creates its slot.
- Whether `rds_superuser` membership lets `dms` `SET session_replication_role` on RDS 16, and whether the master may grant `rds_superuser`.
- The Secrets Manager role's trust: regional principal plus `aws:SourceAccount`.
- Whether the provider shows a perpetual diff on `replication_task_settings` (DMS fills in defaults).
- The `ReplicationTaskIdentifier` dimension value of the CDC latency metrics (`migrate-status` matches it by ARN suffix or by identifier).

## Results
| Measure | Value |
|---|---|
| Full-load time (`make migrate-start`) | `[MEASURE]` |
| Tables / pages migrated, counts and checksums equal (`make verify-data`) | `[MEASURE]` |
| CDC lag, legacy edit to RDS (`make cdc-lag`) | `[MEASURE: CDC lag]` |
| CloudWatch CDC latency, source / target | `[MEASURE]` |
