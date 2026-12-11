# Runbook: cutover and rollback (Issue #10, ADR-002 mode A)

**Status:** reviewed and approved by Jason on 2026-12-10; rehearsed once on 2026-12-09 (write window 248.3 s, read downtime 0 s, rollback 83.6 s; [results](../results.md)) · **Date:** 2026-12-09 · **Related:** [ADR-002](../adr/002-cutover.md), [DMS notes](../notes/dms-migration.md), [results](../results.md)

Moves `wiki.chaujason.dev` from the legacy host (Caddy, Elastic IP) to the target (CloudFront → ALB → Fargate → RDS), then back. Mode A is a hard flip: freeze writes on legacy, drain CDC, finish RDS, flip the Route 53 weights. Rollback flips the weights back. Writes made on the target after the cutover are lost on rollback.

**Downtime target:** the **write window**, from the write freeze until clients get answers from the target, stays under 5 minutes. Reads keep working through the freeze. The probe also reports **read downtime** (seconds without a 2xx/3xx answer) separately.

## Decisions this runbook relies on (Jason, 2026-12-09)
| Decision | Choice | Why |
|---|---|---|
| How weights flip | One Route 53 change batch (`scripts/dns-weights.sh`). Both records have `lifecycle { ignore_changes = [weighted_routing_policy] }` | Atomic and fast. Terraform sets the weights only at create, so a later apply never flips them back |
| Write freeze | `ALTER DATABASE wiki SET default_transaction_read_only = on`, then end Wiki.js's DB sessions (`scripts/legacy-freeze.sql`). DMS's sessions are spared | Reads keep being served until DNS moves |
| Headline downtime | Write window, plus read downtime reported separately | With a read-only freeze, the probe's read downtime is close to 0, which would understate the impact on editors |
| Mode C | Not attempted (see the end) | Stretch goal; mode A first |

## What users see
Tested locally on Wiki.js 2.5.315 with the seed (`make seed-local-up`), 2026-12-09:

| When | Reads | Saves | Logins |
|---|---|---|---|
| Freeze until DNS moves (on legacy) | Work | **Fail at once**: Wiki.js answers `succeeded: false` with Postgres's "cannot execute INSERT in a read-only transaction" | **Hang**: Wiki.js updates `users.lastLoginAt` on login and never answers when that fails |
| After the flip (on the target) | Work | Work | Work. Everyone logs in again: `sessions` isn't migrated (DMS deviation 4) |
| After a rollback (on legacy) | Work | Work again, with no Wiki.js restart | Work |

Wiki.js survives the freeze ending its DB sessions: it logs `Connection ended unexpectedly` and reconnects. Announce the window before starting: "no edits or logins from HH:MM for about 5 minutes".

## Terminals and files
- **Terminal A:** `make probe`, started before the window and left running until after the rollback. It sends a GET to `https://wiki.chaujason.dev/` every second, logging the time, status, backend (`caddy` = legacy, `cloudfront` = target, `none`) and IP.
- **Terminal B:** everything else.
- **Evidence:** `loadtest/results/<YYYY-MM-DD>/` (`RESULTS=` overrides it). It holds:
  - `timeline.log`: every cutover and rollback step, with UTC times from this laptop's clock, the same clock as the probe
  - `probe.log`
  - `k6-legacy.json` and `k6-target.json`

  Commit the directory with the results.

## 1. Before the window (about 30 minutes)
| # | Command | Expect |
|---|---|---|
| 1 | `export AWS_REGION=us-west-2` | Needed only for direct `aws` calls; make sets it itself |
| 2 | `make legacy-up LETSENCRYPT=production` | About 3 min. Production certificates, so every client trusts legacy. Seeds 25 pages and the logo |
| 3 | `make target-up MIN_TASKS=2` | 19–30 min, including the dms layer (30 min on 2026-12-09) |
| 4 | `make edge-check` | All three pass. Run it **before** `migrate-start`: that parks the target's Wiki.js, and `/healthz` through CloudFront then fails |
| 5 | `make migrate-start` | Full load (about 20 s of load), then CDC running |
| 6 | `make verify-data`, then `make migrate-status` | Counts and checksums equal; `validation: 30 Validated \| failed records 0` |
| 7 | `make dns-weights` | `legacy=100 aws=0` |
| 8 | `make loadtest LABEL=legacy` | 2 min at 3 requests/s, every answer from Caddy. Writes `k6-legacy.json` |
| 9 | Terminal A: `make probe` | One line a second, all `200 caddy` |

## 2. Go / no-go
`make cutover` checks the first three gates itself and stops, changing nothing, if one fails. The operator checks the rest.

| Gate | Checked by | No-go action |
|---|---|---|
| Public DNS is `legacy=100 aws=0` | cutover | `make dns-weights`; finish or undo whatever moved it (`make rollback`) |
| DMS task `running`; every table `Validated`; 0 failed records | cutover | `make migrate-status`. "Pending records" means validation hasn't caught up with recent changes yet: wait and check again. Failed records need investigating (DMS notes, "Found in the live run") |
| `make verify-data`: legacy and RDS equal | cutover | Investigate before going on. Don't cut over on unequal data |
| The probe shows only `200 caddy` | operator | Fix legacy first |
| `k6-legacy.json` written, errors < 1% | operator | Rerun `make loadtest LABEL=legacy` |
| `min_tasks` = 2 | cutover warns | `make target-up MIN_TASKS=2` (compute layer only changes) |

## 3. Cutover: `make cutover`
Each step is stamped into `timeline.log`. The last column is what the 2026-12-09 rehearsal measured ([results](../results.md)).

| Step | What happens | Timeline events | 2026-12-09 |
|---|---|---|---|
| gates | As above | `cutover_start` | 113 s up to the freeze, with part 1 of the drain (verify-data runs a Fargate task) |
| drain, part 1 | `cdc-lag` starts its watcher task on RDS. This is before the freeze, so the launch is outside the write window | none | (in the line above) |
| **freeze** | Once the watcher polls: `legacy-freeze.sql` over SSM. The database defaults to read-only and Wiki.js's sessions end | `freeze_requested`, `frozen sessions_ended=N` | 3.3 s; **the write window starts** |
| drain, part 2 | `cdc-lag` edits the lowest-id page on legacy (its `SET` gets through the freeze). The marker reaching RDS proves CDC has applied every earlier commit, because DMS applies in commit order | `drained CDC lag: X s` | 32 s: the marker was on RDS 3.4 s after `frozen` (lag 1.05 s); the watcher task's stop and log read took the other 29 s |
| finish | `migrate-stop`: stop the DMS task, then finalize (NOT NULL constraints, sequences, `offline`, the `dms` login closed), then Wiki.js at `min_tasks` and services-stable | `target_ready` | 157 s |
| check | `/healthz` through CloudFront, then `site-check` through CloudFront: `/`, all 25 pages and the logo answer 200 from CloudFront, before public DNS moves | `target_checked` | 6.6 s |
| **flip** | `dns-weights.sh set 0 100`: one change batch with two UPSERTs, waited until INSYNC | `flip_requested`, `flip_insync`, `cutover_done` | 35 s to INSYNC |
| clients move | Resolvers drop the legacy answer within the 60 s TTL. The probe shows `200 cloudfront`: **the write window ends** at the first CloudFront answer that no Caddy answer follows | none | 13.5 s after INSYNC |

Measured write window: **248.3 s** (limit 300 s), with read downtime 0 s. `migrate-stop` is 63% of it (DMS stop, the finalize task, then 2 Wiki.js tasks to services-stable). If a later run comes close to 300 s, the next savings are:
- not waiting for the drain watcher to stop (29 s): the marker's arrival is the barrier
- the Wiki.js start (ALB health check: 15 s interval, 2 healthy)

## 4. Verify on the target
| # | Command | Expect |
|---|---|---|
| 1 | Terminal A | `200 cloudfront` lines; no Caddy answers after them |
| 2 | `make site-check EXPECT=cloudfront` | `all 27 seed paths ... answered 200 from cloudfront`, through public DNS |
| 3 | `make edit-check MODE=save EXPECT=cloudfront` | Logs in as `admin@techhealth.example` (legacy's admin secret; DMS copied the login), appends a marker comment to `on-call/post-incident-review` and reads it back, every answer from CloudFront. Stamps `test_edit_saved <marker>`. The target takes writes. On a rollback this edit is lost: that is mode A's data-loss window, on purpose. A browser edit as the same admin works too |
| 4 | `make loadtest LABEL=target` | Every answer from CloudFront. Writes `k6-target.json` |

The edge WAF's managed Common rule set answers 403 to a request without a `User-Agent` (`NoUserAgent_HEADER`). Browsers, curl and k6 send one. A script talking to the API must send one too: `edit-check` does, and Node's `https.request` doesn't by default.
| 5 | `make probe-summary` | `write window N s (limit 300s): PASS` and the read downtime |

**No-go after the flip:** any failure in 2 to 4, or errors on the probe that don't clear within a minute. Then roll back.

## 5. Rollback: `make rollback`
Run it on any no-go, and always once in the rehearsal (the done-when needs a successful rollback).

| Step | What happens | Timeline events |
|---|---|---|
| flip | `dns-weights.sh set 100 0` (nothing to do if DNS never moved), waited until INSYNC | `rollback_requested`, `rollback_insync` |
| unfreeze | `legacy-unfreeze.sql`: the read-only default is reset and the read-only sessions end, so Wiki.js reconnects read-write. It flips first, then unfreezes, so the two sides never both take writes from fresh lookups | `unfrozen sessions_ended=N` |
| loss window | From the cutover's `flip_requested` to this flip's INSYNC plus one TTL. Writes made on the target in that window are **not** on legacy | `loss_window <from> <to> <seconds>` |

Then:
1. Terminal A shows `200 caddy` again.
2. `make site-check EXPECT=caddy` passes.
3. `make edit-check MODE=absent EXPECT=caddy`: the step-4.3 marker is not on legacy, which shows the data loss (`test_edit_absent`). Then `make edit-check MODE=save EXPECT=caddy`: legacy takes writes again.
4. Ctrl-C the probe in its terminal (it prints its summary; `pkill -f probe.sh` also kills its subshells, so use Ctrl-C), then run `make probe-summary`: it reports the write window, how long legacy took to answer for good after the rollback, and this client's data-loss window.

**Before another cutover:** `make migrate-status`. Once `migrate-stop` has run, the task is stopped and RDS has been finalized and written to, so start again at `make migrate-start` (a fresh full load).

## 6. If a step fails
`make cutover` prints where things stand and what to run, and stamps `aborted <step>`.

| Failed at | State | Options |
|---|---|---|
| gates | Nothing changed | Fix, then `make cutover` |
| drain (freeze or marker) | Legacy may be read-only; CDC still runs; DNS on legacy | `make cutover` again (the freeze is idempotent), or `make rollback` to unfreeze |
| finish or check | CDC stopped or stopping; RDS may be finalized; legacy read-only; DNS on legacy | Fix the target, then `make cutover FROM=check`; or `make rollback`, then `make migrate-start` before trying again |
| flip | The change batch may or may not have been applied | `make dns-weights` shows where it stands; `make cutover FROM=flip` or `make rollback` |

`FROM=<step>` resumes at gates, freeze, drain, finish, check or flip. The DNS gate always runs. `FROM=drain` drains without freezing again.

## 7. After the rehearsal
1. Commit `loadtest/results/<date>/` and fill in [`docs/results.md`](../results.md).
2. `make down` (about 22 min). It never touches foundation.

## Mode C (not attempted)
Reverse replication (RDS → legacy) would keep post-cutover writes through a rollback. It would need:
- an RDS parameter group with `rds.logical_replication=1` (the data layer has none today; set at create, it needs no reboot)
- a reverse DMS task with RDS as the source and legacy as the target
- a write-capable login on legacy that can `SET session_replication_role`, which means a superuser there
- the same freeze, drain and sequence steps in reverse

ADR-002 makes it a stretch goal, after a clean mode A rehearsal.
