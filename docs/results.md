# Results

Measured numbers for the Wiki.js replatform. `[MEASURE: …]` marks a value not yet measured. How each value is measured: [cutover runbook](runbook/cutover.md). Each rehearsal's raw evidence is in `loadtest/results/<date>/`: `timeline.log`, `probe.log`, `probe-summary.txt`, `k6-legacy.json` and `k6-target.json`.

**Status:** reviewed and approved by Jason on 2026-12-10.

**Rehearsal 2026-12-09** (UTC times on 2026-12-10). Legacy with Let's Encrypt production certificates; target with 2 Fargate tasks; one full mode A cutover, then a rollback. Client: one laptop on a residential connection in California, resolving through its normal resolver.

## Cutover (ADR-002 mode A)
| Measure | Value | Source |
|---|---|---|
| **Write window** (freeze → target answering for good); target < 300 s | **248.3 s: PASS** (freeze 00:21:27.220, the probe on CloudFront for good from 00:25:35.568) | `probe-summary.txt` |
| Read downtime during the cutover (no 2xx/3xx answer) | **0.0 s**: 837 requests, every one 200; 373 from Caddy, then 442 from CloudFront until the rollback | `probe-summary.txt` |
| Freeze requested → applied (SSM) | 3.3 s | `timeline.log`: `freeze_requested` → `frozen` |
| Freeze → CDC marker on RDS | 6.7 s (CDC lag 1.05 s) | cdc-lag output (T1 00:21:33.916) |
| Freeze → drained (marker seen, then the watcher task stopped and its log was read) | 35.5 s | `timeline.log`: `freeze_requested` → `drained` |
| Drained → target ready (`migrate-stop`: DMS stop, finalize task, Wiki.js ×2 stable) | 157.4 s | `timeline.log`: `drained` → `target_ready` |
| Target check through CloudFront (27 seed paths) | 6.6 s | `timeline.log`: `target_ready` → `target_checked` |
| Flip submitted → INSYNC | 35.3 s | `timeline.log`: `flip_requested` → `flip_insync` |
| Flip submitted → this client on the target | 48.8 s (13.5 s after INSYNC) | `timeline.log` + `probe.log` |
| Data lost on cutover (RPO) | 0: the drain marker reached RDS 6.7 s after the freeze, so every earlier legacy commit was on RDS. `verify-data` matched before the freeze (30 tables, 329 rows) | `make cutover` gates and drain |
| Gates before the freeze (DMS validation 30/30, `verify-data`, watcher start) | 112.7 s; outside the write window | `timeline.log`: `cutover_start` → `freeze_requested` |

## Rollback
| Measure | Value | Source |
|---|---|---|
| Rollback requested → legacy answering for good (RTO) | **83.6 s** | `probe-summary.txt` |
| Rollback requested → legacy unfrozen | 70.0 s (flip submitted → INSYNC 61.6 s) | `timeline.log` |
| Data-loss window (server-side, conservative: cutover flip → rollback INSYNC + 60 s TTL) | 533.6 s (00:24:46.761 → 00:33:40.348) | `timeline.log`: `loss_window` |
| Data-loss window seen by the probe (first → last answer from the target) | 441.0 s | `probe-summary.txt` |
| Test edit made on the target, absent on legacy after the rollback; legacy takes a new save | Yes: marker `20261210t002917z-25802` saved through CloudFront, absent on legacy after the rollback; a new save on legacy succeeded | `timeline.log`: `test_edit_*` |

## Load (k6, 3 requests/s for 2 min over `/`, the 25 seed pages and the logo)
| Measure | Legacy (before) | Target (after) | Source |
|---|---|---|---|
| p95 latency | 78.8 ms | 86.7 ms | `k6-legacy.json`, `k6-target.json` (`http_req_duration`) |
| Median latency | 66.2 ms | 71.4 ms | same |
| p99 latency | 204.6 ms | 138.4 ms | same |
| Error rate | 0.00% | 0.00% | same, `http_req_failed` |
| Requests (all answered by the expected backend) | 361 | 360 | same, `http_reqs`, `checks` |

The target adds a hop (CloudFront → ALB → Fargate), and pages aren't cached at the edge by design, so its median is about 5 ms higher; its tail (p99) is lower. Both runs are light and from one client: this compares the two paths, it isn't a capacity test.

## Restore drill (ADR-001 Amendment 2, #22)
How each value is measured: [restore drill runbook](runbook/restore-drill.md). Each drill's result is `docs/results/restore-drill-<date>.json`; its step log is `loadtest/results/<date>/restore-drill.log`.

**Drill 2026-12-10** (UTC times on 2026-12-11). A standalone session: legacy with staging certificates, target with 2 Fargate tasks, a DMS full load (20.09 s, `verify-data` equal on 30 tables and 328 rows), then `migrate-stop`. No DNS flip: the canary, the T2 check and the verify step went to the target through CloudFront. Result: [`restore-drill-2026-12-10.json`](results/restore-drill-2026-12-10.json), **PASS**.

| Measure | Value | Source |
|---|---|---|
| Database recovery time (T0 restore apply starts → T1 restored instance available) | **1031.6 s** (17 min 12 s): T0 02:00:28.096, T1 02:17:39.721. Terraform destroyed the old instance in 8 min 2 s and restored the new one in 10 min 54 s; RDS reported it available about 1 min 45 s before Terraform's follow-up changes finished | `restore-drill-2026-12-10.json`: `db_recovery_s`; the apply log |
| Service recovery time (T0 → T2 new tasks alone serving, targets healthy, seed page 200 through CloudFront) | **1312.0 s** (21 min 52 s): T2 02:22:20.118. T1 → forced deployment 111.5 s (the end of the apply), deployment → T2 168.9 s | same: `service_recovery_s`; `restore-drill.log` |
| Recovery point (recovery point created → T0) | **316.8 s**: created 01:55:11.310 | same: `recovery_point_s` |
| Canary written after the backup, absent after the restore; every seed page present | **Yes**: `canary-after-backup` saved through CloudFront at 01:59:47.291 and listed before the restore (26 pages); after it, absent, with all 25 seed pages present once (25 pages) | same: `canary`, `seed_pages`, `pass` |
| Backup job (start → COMPLETED) | 253.2 s, `DeleteAfterDays = 1` (expires 2026-12-12 01:55 UTC) | `restore-drill.log`: `backup_started` → `backup_completed` |
| A plain data-layer plan after the restore (no `-var`) | No changes: the restored DB is left alone | `terraform plan -detailed-exitcode` exit 0 |

The data-loss window here is the drill's own: the backup was taken on demand five minutes before the "incident". It measures the restore mechanism, not a production recovery point (Amendment 2, scope note).

## Migration
| Measure | Value | Source |
|---|---|---|
| Full load | 20.96 s for 30 tables (2026-12-09 rehearsal); 19.31 s in the #9 run | `make migrate-start`; [DMS notes](notes/dms-migration.md) |
| Verification | Counts and checksums equal (30 tables, 329 rows, 25 pages); DMS validation 30/30, 0 failed records | `make verify-data`, `make migrate-status` |
| CDC lag, legacy edit → RDS | 1.05 s (rehearsal drain); 1.06 s in the #9 run | `make cdc-lag` |

## Cost
| Measure | Value | Source |
|---|---|---|
| Per-session full stack (legacy + target + DMS) | [MEASURE: $/hr]; ADR-001 estimate $0.23–0.26/hr | Cost Explorer, `project` tag (lags about a day) |
| Rehearsal session (legacy-up 15:37 PST to the end of `make down` 16:57 PST: about 1 h 20 min) | [MEASURE: $] | Cost Explorer |
| Target monthly run cost (steady state, without legacy and DMS) | [MEASURE: $/month] | `make cost` / Cost Explorer |
