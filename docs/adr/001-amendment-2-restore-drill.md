# ADR-001 Amendment 2: Weekly restore drill
 
- **Status:** Accepted
- **Date:** 2026-12-06
- **Decided by:** Jason Chau
- **Amends:** ADR-001 "No overnight RDS snapshots" and Amendment 1 "Database snapshots"
- **Repo path:** `docs/adr/001-amendment-2-restore-drill.md`
 
## Context
TechHealth Inc. (fictional) runs a HIPAA-adjacent workload. The HIPAA Security Rule contingency plan standard (45 CFR 164.308(a)(7)) *requires* a data backup plan and a disaster recovery plan. Testing and revising those plans is *addressable*. We implement it by choice, because a backup that has never been restored is not evidence.
 
The current design (ADR-001, Amendment 1) keeps no snapshots. Every session rebuilds the database with the seed loader + DMS, which doubles as the cutover rehearsal. That proves the migration path works, but it never exercises a backup restore, and the recovery time and recovery point stay unmeasured.
 
## Options considered
| Option | Why not / why |
|---|---|
| A. Keep the current design (no snapshots, rebuild with seed + DMS) | Rejected. No restore evidence, and recovery time/point exist only on paper. |
| B. Snapshot nightly (`SNAPSHOT=1` on `make down`, restore next session) | Rejected. Sessions would start from a restore, so the DMS rehearsal gets weaker. Stale snapshots need pruning. |
| **C. Keep the current design and add a weekly restore drill** (one on-demand AWS Backup job, restore it, time it, delete it) | **Chosen.** Nightly rehearsal stays the same. A tested restore with measured numbers costs only pennies. |
 
## Decision
1. Nightly sessions are unchanged: `make down` destroys legacy + target, and the next session rebuilds with seed + DMS. `skip_final_snapshot = true` stays the default, with the `SNAPSHOT=1` override.
2. **Remove the daily AWS Backup plan from Issue #6.** It almost never fires under per-session teardown, and it contradicts this ADR.
3. Once a week, run a **restore drill**:
   - `make backup-now` starts an on-demand AWS Backup job for the target RDS instance into the **foundation** vault, with lifecycle `DeleteAfterDays = 1`.
   - The restore is **codified in Terraform**: `infra/target/data` takes an optional variable `restore_snapshot_identifier` (default `null`) that feeds `snapshot_identifier` on `aws_db_instance`.
4. **Terraform mechanics, stated plainly:**
   - Changing `snapshot_identifier` forces the database to be **replaced**. Terraform destroys the current instance *before* it creates the restored one. This is deliberate, because it is the real production recovery path. It is also destructive: if the restore fails, the data is gone until the next seed + DMS rebuild.
   - Pass the variable **only on the command line** (`-var`, via `make restore-drill`). Never commit it to tfvars. Because a plain apply that *omits* the variable would also change `snapshot_identifier` (back to `null`) and replace the restored database with an empty one, the instance sets `lifecycle { ignore_changes = [snapshot_identifier] }`, and `make restore-drill` triggers the replacement explicitly with `-replace=aws_db_instance.main` plus the `-var`. Later plain applies leave the restored database alone.
   - Keep the same DB identifier so the endpoint doesn't change. After the restore, force a new ECS deployment so the Wiki.js tasks reconnect.
   - `manage_master_user_password` stays on. The restored database keeps the app user from the snapshot, and the app secret in Secrets Manager is unchanged.
 
## When and in what order
Wednesday, **after** the #10 cutover rehearsal succeeds. At that point RDS is the live database. Order:
1. The cutover rehearsal finishes, and the DMS task is **stopped**. Replacing the target mid-CDC would break DMS.
2. Run `make backup-now` and wait for the job to complete. Record when the recovery point was created.
3. **Canary:** write a page `canary-after-backup` through the Wiki.js API. This is the data the "incident" will lose.
4. "Incident": run `make restore-drill BACKUP_ARN=<recovery point ARN>`. **T0** = the apply starts.
5. **T1** = the RDS instance is `available`.
6. Force a new ECS deployment. **T2** = the ALB targets are healthy *and* a known seed page loads through `wiki.chaujason.dev`.
7. `make drill-verify` confirms that the seed pages are present and `canary-after-backup` is **absent**.
8. Run `make down`.
 
**Cut order:** add "restore drill" to the W1 cut list *last*, after CI plan comments. If it's cut, it moves to Week 4B (if chosen) or to the Dec 30–31 buffer. Never cut the cutover video for it.
 
## What we measure (all `[MEASURE: …]` until a drill has run)
- **Database recovery time** = T1 − T0: `[MEASURE: drill DB recovery time]`
- **Service recovery time** = T2 − T0: `[MEASURE: drill service recovery time]`
- **Recovery point (data-loss window)** = the time between the recovery point's creation and the incident (T0). The missing canary page proves the loss; it isn't assumed. `[MEASURE: drill recovery point]`
- `make drill-verify` writes T0, T1 and T2, the recovery point timestamp and the canary result to `docs/results/restore-drill-<date>.json`. `docs/results.md` links to it.
 
**Scope note:** the drill tests the *restore mechanism*. A weekly on-demand backup is not the production recovery point. For production, the recommendation is RDS automated backups with point-in-time recovery (recovery point of about 5 minutes) plus Multi-AZ. That is out of scope here for cost.
 
## Cleanup and cost
- The on-demand backup job sets lifecycle `DeleteAfterDays = 1` (the minimum), so the recovery point expires by itself and the foundation vault can stay empty.
- `make down` destroys the restored instance (`skip_final_snapshot = true`), so no extra delete step is needed.
- Estimated cost per drill: well under $1 (a db.t4g.micro running for about an hour, plus one day of snapshot storage). This is an estimate. Check it in Cost Explorer after the first drill.
 
## Consequences
- ✅ A measured database recovery time, service recovery time and recovery point, for the case study and for interviews.
- ✅ Recovery is codified and repeatable (`make backup-now` → `make restore-drill` → `make drill-verify`).
- ✅ Nightly seed + DMS rehearsals are unchanged.
- ⚠️ The restore replaces the database (destroy before create). A failed restore loses the drill database until the next rebuild. That's acceptable with synthetic data, and it's documented here.
- ⚠️ It adds roughly an hour to an already full Wednesday. It is protected by its place last in the cut order.
- ⚠️ To verify (Issue #7 spike): that an AWS Backup RDS recovery point restores through `snapshot_identifier` by its ARN, and that this works with `manage_master_user_password`.
 
## Out of scope
- Point-in-time recovery and Multi-AZ (they are the production recommendation, see above).
- Cross-region backup copy. This feeds Week 4B if 4B is chosen.
- Customer-managed KMS keys (see the ADR-001 footnote).
 
## Implementation changes (for Claude Code)
**ADR-001 and CLAUDE.md:** change "No overnight RDS snapshots" to "No overnight RDS snapshots; weekly restore drill per Amendment 2."
 
**Issue #6 (Target data layer):** edit it.
- Remove: "AWS Backup plan by tag (daily, 7-day retention)".
- Add: variable `restore_snapshot_identifier` (default `null`) → `snapshot_identifier`. Document that it is passed only by `-var`.
- Done when (addition): `terraform plan` with no `-var` shows no snapshot restore.
 
**New Issue #22: Weekly restore drill** (planned as #11; GitHub issues and PRs share numbers, and #11 is a PR)
- **Context:** ADR-001 Amendment 2. Paths: `scripts/backup-now.sh`, `scripts/restore-drill.sh`, `scripts/drill-verify.sh`, `docs/runbook/restore-drill.md`, `infra/foundation/` (backup role, if missing)
- **Tasks:**
  - [ ] Foundation: an IAM role for AWS Backup to back up and restore RDS, if one doesn't exist yet
  - [ ] `make backup-now`: on-demand backup job (target RDS → foundation vault, `DeleteAfterDays = 1`). Waits until it completes and prints the recovery point ARN and creation time.
  - [ ] `make restore-drill BACKUP_ARN=…`: records T0, applies `infra/target/data` with `-replace=aws_db_instance.main -var restore_snapshot_identifier=…`, records T1, forces a new ECS deployment, records T2
  - [ ] Canary: write `canary-after-backup` through the Wiki.js GraphQL API (reuse the #4 loader's API client)
  - [ ] `make drill-verify`: seed pages present, canary absent, then writes `docs/results/restore-drill-<date>.json`
  - [ ] `docs/runbook/restore-drill.md`: steps 1–8 from this ADR, including the pre-check "DMS task stopped"
- **Out of scope:** point-in-time recovery, cross-region copy, Multi-AZ.
- **Done when:** one drill produces the results JSON with T0/T1/T2, the recovery point and canary-absent = true. After `make down`, no RDS instance remains, and the vault is empty within 24 hours.
- **Model:** Default. **Depends on:** #6, #7, #10.
 
