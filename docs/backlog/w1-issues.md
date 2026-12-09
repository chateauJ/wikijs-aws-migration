# W1 Backlog — wikijs-aws-migration
Source: [ADR-001](../adr/001-target-architecture.md), [ADR-002](../adr/002-cutover.md). One section per GitHub Issue; Issues #1–#10 and #22 carry the same text.

## Build order and lanes
```
#4 seed content ───────────────────────────────────────────────┐ (no AWS, start now)
#1 foundation ──┬── #2 CI                                       │
                ├── #3 legacy ──────────────┐                   │
                └── #5 network ── #6 data ──┼── #9 DMS ─────────┼── #10 cutover + rollback + k6
                                    └── #7 compute ── #8 edge ──┘
#6 + #7 + #10 ── #22 weekly restore drill (Wednesday, after the cutover rehearsal)
```
- **Parallel-safe:** #4 anytime; #2, #3, #5 after #1 (separate state dirs); #9 alongside #7/#8.

**Repo layout used by all Issues:** `infra/bootstrap` (local state), `infra/foundation` (persistent), `infra/legacy`, `infra/target/{network,data,compute,edge,dms}` (separate state per layer), `legacy/`, `seed/`, `scripts/`, `loadtest/`, `docs/runbook/`.
**Make targets:** `foundation-up`, `legacy-up`, `target-up`, `down` (legacy + target only, never foundation), `seed`, `mirror-image`, `migrate-start|status|stop`, `cutover`, `rollback`, `cost`.

---

## #1 Bootstrap repo, foundation stack and cost guardrails
**Context:** ADR-001, ADR-002; paths `infra/bootstrap/`, `infra/foundation/`, `Makefile`, `CLAUDE.md`
**Tasks:**
- [ ] `infra/bootstrap`: S3 state bucket (versioned, SSE-S3, public access blocked); backends use S3 native locking (`use_lockfile = true`, no DynamoDB)
- [ ] Provider `default_tags`: `project=wikijs-aws-migration`, `env`, `owner=jason`
- [ ] Foundation: **import** the Route 53 hosted zone for `chaujason.dev` (Jason registers the domain by hand; Terraform never creates the zone), ACM certs (us-east-1 for `wiki.chaujason.dev`, regional for `origin-wiki.chaujason.dev`) with DNS validation
- [ ] Foundation: ECR repo `wikijs` (scan on push, keep last 5 images), CloudTrail (management events) to a locked-down S3 bucket, AWS Backup vault, SNS alerts topic (email), DMS service roles (`dms-vpc-role`, `dms-cloudwatch-logs-role`)
- [ ] AWS Budgets: $50 account alert, plus a cost alert for VPC endpoint spend (≤ $5/month) filtered on tag `project` (document: activate the cost allocation tag in Billing; takes up to 24 h). Expected W1 total ≈ $8–9
- [ ] Makefile skeleton with all targets above; `make down` refuses to touch foundation
- [ ] `make cost` runs `infracost breakdown` per stack (optional if no API key)
**Out of scope:** legacy and target resources; CI. (The hosted zone is imported, never created.)
**Done when:** foundation applies, then `plan` shows no changes; `dig NS chaujason.dev` returns the Route 53 name servers; both certs are ISSUED; CloudTrail is logging management events to the locked-down bucket; both budgets visible; `make down` with only foundation deployed is a no-op.
 
## #2 CI: GitHub Actions with OIDC (parallel after #1)
**Context:** ADR-001; paths `.github/workflows/`, `infra/foundation/oidc.tf`
**Tasks:**
- [ ] OIDC provider + read-only plan role; trust limited to `repo:chateauJ@102707406/wikijs-aws-migration@1484999596:pull_request` (immutable-ID subject)
- [ ] PR workflow: `terraform fmt -check`, `validate`, `tflint`, `checkov` (fail on HIGH), `plan` per stack posted as a PR comment
- [ ] Guard: fail if any plan contains `aws_nat_gateway`
- [ ] Seed guard: fail if `seed/` matches PHI-like patterns (SSN, MRN, DOB formats)
- [ ] CI badge in README
**Out of scope:** applies from CI (applies stay local and manual for cost control).
**Done when:** a test PR shows green checks and a plan comment; a branch that adds a NAT Gateway fails.
 
## #3 Legacy "on-prem" environment (parallel after #1)
**Context:** ADR-001 (as-is state); paths `infra/legacy/`, `legacy/docker-compose.yml`
**Tasks:**
- [ ] Legacy VPC: one public subnet + IGW (deliberately simple, it plays the on-prem box)
- [ ] EC2 (t3.small, or t4g.small if the pinned image is multi-arch), IMDSv2 required, encrypted gp3, SSM Session Manager only: no key pair, no port 22
- [ ] docker-compose: Wiki.js (pinned 2.x tag), Postgres (pinned major = RDS target major) with `wal_level=logical` and replication slots/senders for DMS CDC, plus a DMS user with replication rights; Caddy for TLS on `wiki.chaujason.dev`
- [ ] Caddy cert persistence: sync Caddy's data dir to S3 on shutdown/boot. Let's Encrypt **staging** CA in dev, **production** CA for the rehearsal and video (frequent rebuilds would hit the 5-duplicate-certs/week limit otherwise)
- [ ] Elastic IP + Route 53 weighted record `legacy`, weight 100, TTL 60 (the cert must be issued while this is the only record)
**Out of scope:** target, DMS, seed content.
**Done when:** `make legacy-up` → `https://wiki.chaujason.dev` serves Wiki.js with a valid cert in ~10 min; `aws ssm start-session` works; no security group allows 22; `make down` destroys cleanly.
 
## #4 Synthetic seed content + idempotent loader (parallel, no AWS)
**Context:** ADR-001 (seed data); paths `seed/pages/`, `seed/load.*`, `seed/docker-compose.local.yml`
**Tasks:**
- [ ] 25 Markdown pages with front-matter (title, path, tags): 6 clinical SOPs, 6 IT runbooks, 5 HIPAA training policy, 4 onboarding, 4 on-call
- [ ] Synthetic banner on every page; role titles only ("Charge Nurse", "On-call SRE"), no personal names, no patient data
- [ ] Loader uses the Wiki.js GraphQL API (API key from env) and creates or updates pages by path
- [ ] Local compose for testing the loader
**Out of scope:** AWS.
**Done when:** `make seed WIKI_URL=http://localhost:3000` run twice → exactly 25 pages, no duplicates; the CI PHI guard passes.
**As built (beyond the issue text, for #9, approved by Jason 2026-12-09):** the loader also finishes the setup wizard of a fresh Wiki.js with an admin login, and seeds legacy by default (`make legacy-up` runs it): admin login in a write-only legacy secret, requests pinned to the host's IP, Let's Encrypt staging certificates verified against a bundled set of staging roots. Plus one uploaded image asset, so the DMS run moves binary data too.
 
## #5 Target network (parallel after #1)
**Context:** ADR-001 network section; path `infra/target/network/`
**Tasks:**
- [ ] VPC across 2 AZs: public (ALB only), private-app and private-data subnets; **no NAT Gateway**
- [ ] S3 gateway endpoint; interface endpoints `ecr.api`, `ecr.dkr`, `logs`, `secretsmanager` (+ `ssm`, `ssmmessages` if ECS Exec is used)
- [ ] Variable `endpoint_az_count` (1 for dev sessions, 2 for demo day); this is the main cost lever
- [ ] VPC peering legacy ↔ target (for DMS) + routes
- [ ] Security groups, least privilege: ALB ← CloudFront origin-facing prefix list; app ← ALB; RDS ← app + DMS; DMS → legacy:5432
**Out of scope:** flow logs (stretch).
**Done when:** apply/destroy clean; CI NAT guard passes; SG rules match the list above.
 
## #6 Target data layer
**Context:** ADR-001 data section and [Amendment 2](../adr/001-amendment-2-restore-drill.md); path `infra/target/data/`
**Tasks:**
- [ ] RDS Postgres single-AZ (per ADR-001), same major as legacy (16), db.t4g.micro, private-data subnets, not public, encrypted with `aws/rds`
- [ ] Master password via `manage_master_user_password` (RDS-managed secret)
- [ ] App DB user secret in Secrets Manager with `recovery_window_in_days = 0` (nightly destroy/recreate would otherwise collide on the name)
- [ ] Variable `restore_snapshot_identifier` (default `null`) → `snapshot_identifier`, for the weekly restore drill (#22). Pass it **only by `-var`** (from `make restore-drill`), never in tfvars. It forces replacement, so passing it restores the DB in place; a later plain apply keeps the state value and doesn't replace it again.
- [ ] `skip_final_snapshot = true` by default; `SNAPSHOT=1` opt-in override (confirmed 2026-12-06)
- ~~AWS Backup plan by tag (daily, 7-day retention)~~: removed by Amendment 2 (the weekly restore drill, #22, replaces it)
**Out of scope:** DMS; the restore drill itself (#22).
**Done when:** the app SG can connect (one-off check task or psql via SSM); `make down` leaves no snapshots unless `SNAPSHOT=1`; `terraform plan` with no `-var` shows no snapshot restore.
 
## #7 Target compute: ECS Fargate + ALB
**Context:** ADR-001 compute section; paths `infra/target/compute/`, `scripts/mirror-image.sh`
**Tasks:**
- [ ] `make mirror-image`: pull the pinned Wiki.js tag and push to ECR (tasks can't reach Docker Hub without NAT)
- [ ] **Spike first:** confirm Wiki.js starts and runs with no internet egress (offline mode) and with HA mode on (needed for more than 1 task). Record the result in `docs/notes/wikijs-spike.md`
- [ ] Task definition: DB config from Secrets Manager, logs to CloudWatch, health check (verify the Wiki.js health path for the pinned tag)
- [ ] ALB (HTTPS, `origin-wiki.chaujason.dev` cert), only CloudFront prefix list + secret custom header allowed
- [ ] Service: variable `min_tasks` (1 in dev, 2 for rehearsal/video), max 3, across 2 AZs; target tracking at CPU 60%
- [ ] Alarms → SNS: ALB 5xx, unhealthy hosts, RDS CPU, RDS free storage
**Out of scope:** CloudFront, WAF, DNS cutover.
**Done when:** `make target-up` with `min_tasks=2` → 2 healthy tasks; stopping a task gets it replaced; spike notes committed.
 
## #8 Edge: CloudFront + WAF + weighted record
**Context:** ADR-001 edge section, ADR-002; path `infra/target/edge/`
**Tasks:**
- [ ] CloudFront: origin = ALB over HTTPS with the secret header; caching off for dynamic paths, on for static assets; alternate name `wiki.chaujason.dev`
- [ ] WAF web ACL: AWS managed Common + KnownBadInputs rule groups + a rate-based rule
- [ ] Route 53 weighted alias record `aws` → CloudFront, **weight 0**
**Out of scope:** changing weights (that's #10).
**Done when:** `curl https://wiki.chaujason.dev --connect-to ::<cf-domain>` returns the target wiki; a test SQLi query string gets a 403; public DNS still resolves only to legacy.
 
## #9 DMS migration: full load + CDC
**Context:** ADR-001 data section, ADR-002; paths `infra/target/dms/`, `scripts/migrate-*.sh`, `scripts/sync-sequences.sql`
**Tasks:**
- [ ] DMS replication instance (dms.t3.micro, private-data subnet); source endpoint = legacy over peering, target = RDS, credentials from Secrets Manager
- [ ] Order: start target Wiki.js once to create the schema → scale to 0 → DMS `full-load-and-cdc` with `TRUNCATE_BEFORE_LOAD`, validation on
- [ ] Post-load script to reset Postgres sequences (DMS doesn't carry sequence values)
- [ ] `make migrate-start | migrate-status` (shows CDC latency) `| migrate-stop`
- [ ] `scripts/verify-data.sh`: row counts per table + page count, legacy vs. RDS
**Out of scope:** DNS changes.
**Done when:** counts match after full load; a page edited on legacy shows up on RDS within `[MEASURE: CDC lag]` seconds.
**As built:** `dms.t3.small` (micro isn't orderable in us-west-2), and `DO_NOTHING` after one multi-table `TRUNCATE` instead of `TRUNCATE_BEFORE_LOAD` (per-table truncates hit the foreign keys); see `docs/notes/dms-migration.md` for these and the other deviations. Live run (2026-12-09): full load 19.31 s for 30 tables, counts, checksums and DMS validation all equal, CDC lag 1.06 s.
 
## #10 Cutover + rollback runbook, measurement and load tests
**Context:** ADR-002 (traffic mode A); paths `docs/runbook/`, `scripts/`, `loadtest/`
**Tasks:**
- [ ] `docs/runbook/cutover.md`: pre-checks, go/no-go gates, write freeze, CDC drain, sequence sync, set `min_tasks=2`, flip weights, verification, rollback steps
- [ ] `scripts/probe.sh`: request every 1 s, log timestamp + status + which backend answered (CloudFront vs. Caddy headers) → prints downtime window
- [ ] `make cutover` / `make rollback`: Route 53 change batches (legacy 100/aws 0 ⇄ 0/100)
- [ ] Rollback per ADR-002 mode A: flip weights back and log the data-loss window (stretch, mode C: reverse DMS task RDS → legacy, which needs `rds.logical_replication=1` on RDS)
- [ ] k6 scenario run against legacy (before) and target (after): p95 latency, error rate, results JSON in `loadtest/results/`
- [ ] `docs/results.md` template: downtime, RTO/RPO, p95, monthly cost, all as `[MEASURE: …]` until measured
**Out of scope:** recording the video (Jason, Thursday).
**Done when:** one full rehearsal produces a probe log with downtime < 5 min, k6 before/after JSON, and a successful rollback; the runbook has been reviewed by Jason.
 
 
## #22 Weekly restore drill

**Context:** ADR-001 Amendment 2 (`docs/adr/001-amendment-2-restore-drill.md`). Paths: `scripts/backup-now.sh`, `scripts/restore-drill.sh`, `scripts/drill-verify.sh`, `docs/runbook/restore-drill.md`, `infra/foundation/` (backup role, if missing)
**Tasks:**
- [ ] Foundation: an IAM role for AWS Backup to back up and restore RDS, if one doesn't exist yet
- [ ] `make backup-now`: on-demand backup job (target RDS → foundation vault, `DeleteAfterDays = 1`). Waits until it completes and prints the recovery point ARN and creation time.
- [ ] `make restore-drill BACKUP_ARN=…`: records T0, applies `infra/target/data` with `-var restore_snapshot_identifier=…`, records T1, forces a new ECS deployment, records T2
- [ ] Canary: write `canary-after-backup` through the Wiki.js GraphQL API (reuse the #4 loader's API client)
- [ ] `make drill-verify`: seed pages present, canary absent, then writes `docs/results/restore-drill-<date>.json`
- [ ] `docs/runbook/restore-drill.md`: steps 1–8 from the amendment, including the pre-check "DMS task stopped"
**Out of scope:** point-in-time recovery, cross-region copy, Multi-AZ.
**Done when:** one drill produces the results JSON with T0/T1/T2, the recovery point and canary-absent = true. After `make down`, no RDS instance remains, and the vault is empty within 24 hours.
**Model:** Default. **Depends on:** #6, #7, #10.
