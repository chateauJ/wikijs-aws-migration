# Runbook: weekly restore drill (Issue #22, ADR-001 Amendment 2)

**Status:** draft for Jason's review; drilled once on 2026-12-10 (database recovery 1031.6 s, service recovery 1312.0 s, recovery point 316.8 s, PASS; [results](../results.md)) · **Date:** 2026-12-10 · **Related:** [Amendment 2](../adr/001-amendment-2-restore-drill.md), [cutover runbook](cutover.md), [results](../results.md)

Proves that the target database can be restored from a backup, and measures how long that takes and how much data it loses. One on-demand AWS Backup job copies the target RDS instance into the foundation vault. A canary page is written after it. Then Terraform replaces the instance with one restored from the recovery point: this is the "incident". The drill passes when the seed pages are back and the canary is gone.

**What it measures** (all written to `docs/results/restore-drill-<date>.json` by `make drill-verify`):

| Measure | Definition |
|---|---|
| Database recovery time | T1 − T0. T0 is when the restore apply starts. T1 is the first time RDS reports the restored instance (created after T0) `available` |
| Service recovery time | T2 − T0. T2 is when the forced ECS deployment alone serves at its desired count, every ALB target is healthy, and a seed page answers 200 from CloudFront for `wiki.chaujason.dev` |
| Recovery point (data-loss window) | T0 minus the recovery point's creation time. The missing canary proves the loss rather than assuming it |

T0, T1, T2 and the canary time come from this laptop's clock. The recovery point's creation time comes from AWS Backup.

**Scope:** this tests the restore *mechanism*. A weekly on-demand backup is not the production recovery point. For production, the recommendation is RDS automated backups with point-in-time recovery plus Multi-AZ (Amendment 2, out of scope for cost).

## Before you start
- **Destructive by design.** `make restore-drill` destroys the target RDS instance *before* it creates the restored one, because that is the real recovery path. If the restore fails, the drill database is gone until the next rebuild (seed + DMS). The data is synthetic, so that's acceptable.
- **Everything goes to the target only.** The canary, the T2 page check and the verify step connect to the CloudFront distribution with `wiki.chaujason.dev` as the name (TLS and Host), whatever public DNS answers. So the drill works before or after a cutover flip, and it never reads legacy by mistake. Every answer must carry CloudFront's headers.
- **The admin login is legacy's** (`wikijs-legacy/wiki/admin`), which DMS copied to RDS. So legacy must still be up when you run `drill-canary` and `drill-verify`.
- **Evidence:** every step is stamped into `loadtest/results/<YYYY-MM-DD>/restore-drill.log`. The directory is the same as the day's cutover evidence, and `RESULTS=` overrides it. A drill that crosses midnight needs `RESULTS=` set to the start day. The result goes to `docs/results/restore-drill-<YYYY-MM-DD>.json` (`DRILL_JSON=` overrides it). Commit both.
- **Foundation:** `make backup-now` runs the job as the foundation's `wikijs-backup` role. If that role is missing, run `make foundation-up` once.

## 0. Bring the target up with live data (about 40 minutes)
Skip this if the cutover rehearsal has just finished: `make cutover` already ran `make migrate-stop`, and RDS is the live database.

| # | Command | Expect |
|---|---|---|
| 1 | `make legacy-up` | Seeds 25 pages and the logo. Staging certificates are fine: the drill never reads legacy over TLS |
| 2 | `make target-up` | Network, data, compute, edge, dms |
| 3 | `make migrate-start`, then `make verify-data` | Full load, then CDC; counts and checksums equal |
| 4 | `make migrate-stop` | DMS task stopped, RDS finalized, Wiki.js running on RDS |

## 1–8. The drill (Amendment 2, "When and in what order")
| # | Step | Command | Expect |
|---|---|---|---|
| 1 | **Pre-check: DMS task stopped** | `make migrate-status` | Task `stopped`. Replacing RDS mid-CDC would break DMS. `backup-now` and `restore-drill` also check this and refuse if the task is running |
| 2 | Backup | `make backup-now` | Starts one job into the `wikijs` vault with `DeleteAfterDays = 1`, and waits for `COMPLETED` (4 min 13 s on 2026-12-10). Prints the **recovery point ARN** and its **creation time**, and logs both |
| 3 | Canary | `make drill-canary` | Writes page `canary-after-backup` on the target through the Wiki.js API (refused before a backup), then reads it back and logs `canary_saved` |
| 4 | "Incident", **T0** | `make restore-drill BACKUP_ARN=<recovery point ARN>` | Checks first: DMS stopped; the ARN is a `COMPLETED` recovery point of this DB in the vault; a canary was saved after it; the plan replaces `aws_db_instance.main`. Shows the plan and asks. Then it stamps T0 and applies with `-var restore_snapshot_identifier=<ARN>` |
| 5 | **T1** | (same command) | T1 is logged when RDS reports the restored instance `available`. The apply takes about 20 minutes: on 2026-12-10, destroy 8 min 2 s, restore 10 min 54 s, and T1 came 1031.6 s after T0 |
| 6 | **T2** | (same command) | Forces a new ECS deployment. T2 is logged once only the new tasks serve, every ALB target is healthy, and `/on-call/post-incident-review` answers 200 from CloudFront. Prints the three measures |
| 7 | Verify | `make drill-verify` | Every seed page is present once and `canary-after-backup` is **absent**. Writes the JSON and prints PASS |
| 8 | Teardown | `make down` | Destroys the restored instance (`skip_final_snapshot = true`), and everything else per session |

Never put `restore_snapshot_identifier` in a tfvars file: the restore must be a deliberate, one-off action. `snapshot_identifier` is optional and computed, so a later plain `terraform apply` of the data layer (with the variable unset) plans no change and leaves the restored database alone.

## Verified in the first drill (2026-12-10)
- An AWS Backup recovery point restores through `snapshot_identifier` given its ARN (`arn:aws:rds:…:snapshot:awsbackup:job-…`), and the restore works with `manage_master_user_password` on: Wiki.js logged in to the restored database with the unchanged app secret. Amendment 2 listed both as "to verify".
- The plan replaces three things: the DB (destroy, then create), the `db-bootstrap` task definition and its execution role's policy (both reference the replaced DB's address and master secret). After the restore, a plain plan of the data layer shows no changes.
- `backup-now` refused while CDC ran, and started no job.

## If something fails
| Where | What you see | Do |
|---|---|---|
| `backup-now` | `job ... ended FAILED: <message>` | Fix the cause in the message (most often the role or the instance's state), then run it again. Nothing was destroyed |
| `restore-drill` checks | `refused ...` / `aborted, nothing changed` | Nothing was changed. Do what the message says (for example `make drill-canary`, or stop DMS) |
| `restore-drill` apply | `the apply failed after T0` | The old instance may already be gone. Fix the cause and run the same `make restore-drill BACKUP_ARN=...` again: it plans the restore again. Or give up and run `make down`; the next session rebuilds with seed + DMS |
| `restore-drill` T2 | `the forced deployment ...` or `Wiki.js is not back after 900 s` | Check the service events and the task logs (`/ecs/wikijs`). The DB is restored, so `make drill-verify` can still run once Wiki.js is healthy, but T2 is missing and it refuses to write the JSON. Rerun the drill from step 2 |
| `drill-verify` | `canary-after-backup: STILL THERE` | The database wasn't restored from this backup. The JSON records `"pass": false`. Don't report the drill as passed |

## Cleanup and checks afterwards
- After `make down`, no RDS instance remains: `aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'` returns `[]`.
- The vault is empty **within 24 hours** (the recovery point expires by its lifecycle): `aws backup describe-backup-vault --backup-vault-name wikijs --query NumberOfRecoveryPoints` returns `0`. To empty it at once, run `aws backup delete-recovery-point --backup-vault-name wikijs --recovery-point-arn <ARN>`.
- Cost per drill: well under $1 (a db.t4g.micro for about an hour, plus a day of snapshot storage). Check it in Cost Explorer a day later.
