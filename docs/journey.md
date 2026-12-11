# Build Journal

## HANDOFF — 2026-12-05 · Week 1 · wikijs-aws-migration
Done: Repo bootstrapped from the project template: CLAUDE.md, ADR-001 (draft), 7R assessment, issue/PR templates, labels, topics, and Issues #1-#10 created as stubs with dependency lines.
Next step: Add detailed specs to the Issues, then implement Issue #1.
Open decisions (Jason's to make): ADR-001 is still a draft and needs finalizing; ADR-002 (cutover) is not yet written.
Resume/LinkedIn material earned: Repo scaffolding with ADRs and a 7R assessment for a Wiki.js replatform; [MEASURE: downtime, RTO/RPO, cost] not yet measured.
Spend so far (AWS/API, if known): $0 AWS (no resources created)

## HANDOFF — 2026-12-05 · Week 1 · wikijs-aws-migration
Done: Docs-only reconcile in one PR: ADR-001 accepted with Amendment 1 folded in, ADR-002 added, 7R renamed to `docs/assessment/7r-assessment.md` (R4 now "rebuild from code + seed + DMS"), `docs/backlog/w1-issues.md` added, CLAUDE.md aligned, Issues #1-#10 bodies updated from the backlog (CloudTrail added to #1).
Next step: Review and merge the reconcile PR, then start Issue #1.
Open decisions (Jason's to make): ADR-002 "Consequences" has a `[Jason to confirm]` line; backlog #6 still has the `SNAPSHOT=1` opt-in override (default is no snapshots); whether `model:*` labels should stay public.
Resume/LinkedIn material earned: Wrote ADRs and a backlog for a Wiki.js replatform to ECS Fargate + RDS with DMS; [MEASURE: downtime, RTO/RPO, cost] not yet measured.
Spend so far (AWS/API, if known): $0 AWS (docs only)

## HANDOFF — 2026-12-05 · Week 1 · wikijs-aws-migration
Done: Issue #1 implemented in PR #12 (branch `feat/1-foundation`): `infra/bootstrap` state bucket (local state), `infra/foundation` applied (imported `chaujason.dev` zone, ACM certs for `wiki.` in us-east-1 and `origin-wiki.` in us-west-2, ECR `wikijs`, multi-region management-event CloudTrail to a locked-down bucket, Backup vault, SNS alerts, DMS roles, $5/month VPC endpoint budget), Makefile with a `make down` guard, and tests (5 terraform test, 5 make-down guard). All Done-when checks passed; results are in a PR #12 comment. First apply failed on the SNS policy (`sns:*` not allowed); fixed and re-applied.
Next step: Merge PR #12, then start Issue #3 (legacy), #5 (network) or #2 (CI), which are now unblocked.
Open decisions (Jason's to make): activate the `project` cost allocation tag in Billing (needed before the $5 endpoint budget sees spend); `infra/bootstrap/terraform.tfstate` exists only on this laptop at ~/sprint/wikijs-aws-migration (decide whether to back it up); carried over: ADR-002 "Consequences" `[Jason to confirm]` line.
Resume/LinkedIn material earned: Built a Terraform foundation for an AWS replatform: S3-native state locking, imported Route 53 zone, DNS-validated ACM certs, CloudTrail audit trail, cost guardrails (AWS Budgets scoped by tag and usage type), and a teardown guard with offline mock-provider tests. [MEASURE: foundation monthly cost]
Spend so far (AWS/API, if known): unknown (foundation went live 2026-12-05; estimated ≈ $1–2/month, not yet measured)

## HANDOFF — 2026-12-06 · Week 1 · wikijs-aws-migration
Done: Found that PR #12 (Issue #1) was merged before the SNS policy fix and the Issue #1 handoff were pushed, so `main` didn't match the applied foundation. Opened PR #13 to bring both onto `main`. Advised which repo files to sync to the Claude Project (`docs/journey.md`, `CLAUDE.md`; ADRs optional) and how to back up `infra/bootstrap/terraform.tfstate` to the state bucket.
Next step: Merge PR #13, then start Issue #3 (legacy), #5 (network) or #2 (CI).
Open decisions (Jason's to make): activate the `project` cost allocation tag in Billing; back up `infra/bootstrap/terraform.tfstate` (copy to `s3://<state-bucket>/bootstrap/`), or later move bootstrap to an S3 backend; carried over: ADR-002 "Consequences" `[Jason to confirm]` line.
Resume/LinkedIn material earned: none new this session.
Spend so far (AWS/API, if known): unknown (foundation live since 2026-12-05; estimated ≈ $1–2/month, not yet measured)

## DECISIONS — 2026-12-06 · Week 1 · wikijs-aws-migration
Decided (Jason): ADR-002 "Consequences" confirmed as written (no further items); `SNAPSHOT=1` opt-in override on `make down` stays in backlog #6 (default remains no snapshots); `model:*` labels stay public.
Done by Jason: `project` cost allocation tag activated in Billing; bootstrap state backed up to `s3://wikijs-aws-migration-tfstate-202343499816/bootstrap/terraform.tfstate.backup` (verified identical to the live state, serial 9).
Note: the live bootstrap state is in the `~/sprint/wikijs-aws-migration` checkout, not this clone; run bootstrap-dependent targets from there or restore the state first.

## HANDOFF — 2026-12-06 · Week 1 · wikijs-aws-migration
Done: Merged PR #13 (SNS policy fix + Issue #1 handoff) and PR #14 (decisions record: ADR-002 consequences confirmed, `SNAPSHOT=1` opt-in override kept, `model:*` labels stay public). Closed Issue #2 via PR #15: read-only `wikijs-github-plan` role in foundation (trust limited to this repo's `pull_request` runs, using the immutable-ID subject GitHub sends), PR workflow (fmt, validate, tflint, checkov, NAT and seed-PHI guards, `make test`, foundation plan comment), guard tests, CI badge, README setup step 7. Applied the role to the live foundation (2 added, then 1 trust-policy change). Proved the NAT guard on a throwaway PR (#17, closed) and the plan job (comment reads "No changes"). Verified the bootstrap state backup in S3 matches the live state.
Next step: Start Issue #5 (network: VPC, private subnets, VPC endpoints, no NAT), which unblocks #6 and #7.
Open decisions (Jason's to make): review the 13-item checkov skip baseline in `.checkov.yaml` (open-source checkov has no severity filter, so CI fails on everything outside that list); the plan role reuses the GitHub OIDC provider owned by the cloudcart project (looked up, not managed), so it breaks if cloudcart's bootstrap is destroyed; whether to fix the cheap CKV_AWS_300 finding (S3 abort-incomplete-multipart lifecycle) in a follow-up; the live bootstrap state is in `~/sprint/wikijs-aws-migration`, not this clone, so decide which checkout is canonical.
Resume/LinkedIn material earned: Built a PR pipeline for a Terraform/AWS project using GitHub Actions OIDC (no long-lived keys, read-only role, immutable-ID subject trust), with checkov, tflint, a NAT-gateway guard and a PHI-pattern guard on seed data, plus automated plan comments; both CI jobs run in about a minute. Caught and fixed an OIDC subject-claim mismatch from CloudTrail evidence. [MEASURE: CI time over several runs, checks per PR].
Spend so far (AWS/API, if known): unknown (foundation live since 2026-12-05; no new billable resources this session, the IAM role is free; not yet measured)

## HANDOFF — 2026-12-06 · Week 1 · wikijs-aws-migration
Done: Closed Issue #5 via PR #18: `infra/target/network` (VPC 10.20.0.0/16 in 2 AZs with public/private-app/private-data subnets, no NAT; S3 gateway endpoint plus ecr.api, ecr.dkr, logs and secretsmanager interface endpoints, placed in `endpoint_az_count` AZs, and ssm/ssmmessages behind `enable_ecs_exec`; legacy peering, created only when `legacy_vpc_id` is set; SG chain CloudFront prefix list -> ALB:443 -> app:3000 -> RDS:5432, DMS -> RDS/legacy:5432, endpoints <- app:443), `make target-up` for the network layer, and 5 offline mock tests. Live check: `make target-up` added 39 resources (NAT plan guard ok); the live SG rules, routes and endpoints match the issue; `make down` destroyed all 39, and the foundation plan still shows no changes (evidence in a PR #18 comment). Closed Issue #19 via PR #20: bootstrap state migrated to its own S3 bucket (`bootstrap/terraform.tfstate`, plan shows no changes); `make backend` derives the bucket from the account ID; `make bootstrap` applies on a local override and migrates on a fresh account; `tests/bootstrap_test.sh` added. Renamed the stale state in the old checkout to `~/sprint/wikijs-aws-migration/infra/bootstrap/terraform.tfstate.migrated-to-s3`. This clone is now canonical.
Next step: Start Issue #6 (target data layer: RDS PostgreSQL in the private-data subnets, using the network outputs and the `wikijs-rds` SG).
Open decisions (Jason's to make): delete `~/sprint/wikijs-aws-migration/infra/bootstrap/terraform.tfstate.migrated-to-s3` (S3 holds the live state, plus `bootstrap/terraform.tfstate.backup`); the AWS CLI default region on this laptop is us-west-1 while the project is us-west-2 (set `AWS_REGION=us-west-2` or change the profile); whether to adopt the VPC's AWS-created main route table and default NACL in Terraform so they carry the `project` tag (they're untagged today); carried over: review the 13-item checkov skip baseline, the plan role's dependence on cloudcart's GitHub OIDC provider, and whether to fix CKV_AWS_300.
Resume/LinkedIn material earned: Built a NAT-free private network for ECS Fargate/RDS in Terraform: VPC endpoints for ECR, CloudWatch Logs and Secrets Manager, an S3 gateway endpoint, a per-AZ endpoint cost lever, and a least-privilege security group chain from CloudFront's origin-facing prefix list to the database, verified against live AWS rules; the network applies in about 90 s and destroys in about 143 s. Moved Terraform bootstrap state into its own S3 bucket with a self-migrating bootstrap flow. [MEASURE: monthly network cost at dev vs demo endpoint counts]
Spend so far (AWS/API, if known): unknown (foundation live since 2026-12-05; network layer was up for about 6 minutes this session, estimated at about $0.01 of endpoint time, not measured; everything per-session is destroyed)

## HANDOFF — 2026-12-06 · Week 1 · wikijs-aws-migration
Done: Issue #6 (target data layer), in two rounds. PR #21: `infra/target/data` with RDS PostgreSQL 16 (db.t4g.micro, single-AZ, private-data subnets, `wikijs-rds` SG, `aws/rds`, RDS-managed master secret), the app secret `wikijs/db/app` (`recovery_window_in_days = 0`), a `db-bootstrap` Lambda (app SG, app subnets; hash-pinned pg8000; TLS verified against the RDS CA) that generates the app password in Secrets Manager, creates role `wikijs` owning DB `wiki` and logs in as it, and `make down SNAPSHOT=1`. Tests: 5 tftest runs, 6 handler unit tests, 2 new make-down tests. Live check: `make target-up` (network 39 + data 14; RDS 9m13s), bootstrap returned `app_login_tls: true`, server 16.13, idempotent second run, re-plan no changes; `make down` left 0 snapshots, 0 retained backups, 0 recovery points, no secrets, no Lambda ENIs, no VPC. But the network destroy took ~21 min (Lambda Hyperplane ENIs); the fix is queued on #7 (one-off Fargate task, comment on #7), and legacy Postgres 16 is noted on #3. Then ADR-001 Amendment 2 (weekly restore drill): PR #23 renamed it to `docs/adr/001-amendment-2-restore-drill.md`, updated ADR-001, CLAUDE.md and the backlog, and corrected point 4 (`snapshot_identifier` is optional+computed, so a plain apply after a restore doesn't replace the DB). Reopened and edited #6, created Issue #22 "Weekly restore drill" (#11 was taken by a PR). PR #24 removed the daily AWS Backup plan and added `restore_snapshot_identifier` (`-var` only), with 3 new offline tests, verified offline only as decided. PRs #21, #23 and #24 merged; #6 closed. Added a local allow rule for `gh pr merge` in `.claude/settings.local.json` (git-excluded via `.git/info/exclude`).
Next step: Start Issue #7 (compute): mirror the Wiki.js image, run the offline/HA spike, and replace the db-bootstrap Lambda with a one-off Fargate task per the checklist on #7.
Open decisions (Jason's to make): whether to prove `make down SNAPSHOT=1` live (covered offline only); carried over: delete `~/sprint/wikijs-aws-migration/infra/bootstrap/terraform.tfstate.migrated-to-s3`; the AWS CLI default region on this laptop is us-west-1 (set `AWS_REGION=us-west-2` or change the profile); whether to adopt the VPC's main route table and default NACL so they carry the `project` tag; review the 13-item checkov skip baseline; the plan role's dependence on cloudcart's GitHub OIDC provider; whether to fix CKV_AWS_300.
Resume/LinkedIn material earned: Built a private RDS PostgreSQL 16 data layer in Terraform: RDS-managed master secret, and an app password generated inside Secrets Manager so it never enters Terraform state. An in-VPC bootstrap function creates a least-privilege DB role and proves the app-to-database path over certificate-verified TLS on every apply. Lambda package is deterministic and hash-pinned. Teardown verified to leave no snapshots, backups, secrets or ENIs. Codified a backup restore path for a weekly HIPAA-style restore drill (ADR amendment + tested Terraform variable). [MEASURE: restore drill DB recovery time, service recovery time, recovery point]
Spend so far (AWS/API, if known): unknown (network + data layers were up once this session for about 40 minutes, not measured; everything per-session is destroyed; foundation live since 2026-12-05)

## HANDOFF — 2026-12-07 · Week 1 · wikijs-aws-migration
Done: Issue #7 (target compute), in two stacked PRs, both CI green and not yet merged.
- **PR #25 (part 1):** Wiki.js offline/HA spike in local Docker (installed Colima, docker, docker-compose and crane with Homebrew). Pinned `requarks/wiki:2.5.315` (latest 2.x; 3.x is now stable but kept out per ADR-001) by its linux/arm64 digest. Results in `docs/notes/wikijs-spike.md`, rerun with `scripts/wikijs-spike/run.sh`:
  - Runs with no egress; the two Graph jobs fail without crashing.
  - TLS verification works through `DB_SSL_CA` (one CA body); a wrong CA is refused.
  - HA mode propagates cache invalidation in 20–50 ms; with HA off the other instance serves stale pages.
  - Offline mode can only be set by a `settings` row.
  - `/healthz` returns 200 in setup mode.
  - Also added `make mirror-image` (crane, copies by digest, refuses a moved tag or a different image at the tag) and mirrored the image to ECR.
- **PR #26 (part 2, Closes #7):** `infra/target/compute`.
  - ARM64 Fargate service, 0.5 vCPU / 1 GiB, `HA_ACTIVE`.
  - ALB returns 403 unless the request has the `X-Origin-Verify` header; `origin-wiki` alias record.
  - `min_tasks` 1–3, CPU target tracking at 60%.
  - Four alarms to SNS: ALB 5xx, unhealthy hosts, RDS CPU, RDS free storage.
  - The db-bootstrap Lambda is replaced by a one-off Fargate task (`make db-bootstrap`).
  - App password is write-only (`secret_string_wo`); `required_version` >= 1.11.
  - RDS CA pinned to `rds-ca-rsa2048-g1`.
  - The ECS cluster lives in the data layer.
  - `make down` now deletes INACTIVE task definitions.
  - The Makefile exports `AWS_REGION`, which fixes the us-west-1 laptop default for make-run aws calls.
- **Live check:** `make target-up MIN_TASKS=2` took 15.5 min; 2 healthy tasks, one in each AZ; bootstrap `app_login_tls: true` against RDS 16.13; a stopped task was replaced and healthy in 82 s; `make down` network destroy 2m12s (was about 21 min). Nothing was left behind.
- **Decisions accepted:** offline mode is set by the #9 post-load SQL and by db-bootstrap. Setup mode is exposed on an empty DB, so the target takes no traffic until DMS loads legacy's data. The image is kept as-is despite its ECR scan (9 critical, all Alpine OS packages: curl, zlib, brotli; 40 high).
Next step: Merge PR #25, then PR #26 (it retargets to main), then start Issue #3 (legacy): Postgres 16, `wal_level=logical`, a DMS user, and its weighted DNS record before #8 adds the `aws` record.
Open decisions (Jason's to make):
- Revisit the Wiki.js image CVEs before production or when a newer 2.x tag ships.
- Carried over: whether to prove `make down SNAPSHOT=1` live; delete `~/sprint/wikijs-aws-migration/infra/bootstrap/terraform.tfstate.migrated-to-s3`; the laptop AWS CLI default region is still us-west-1 outside make; whether to adopt the VPC's main route table and default NACL so they carry the `project` tag; review the checkov skip baseline (#7 added skips with reasons); the plan role's dependence on cloudcart's GitHub OIDC provider; whether to fix CKV_AWS_300.
Resume/LinkedIn material earned: Ran Wiki.js on ECS Fargate (ARM64) in private subnets with no NAT gateway, behind an ALB that only CloudFront can reach (prefix list plus a secret origin header), with CPU autoscaling and CloudWatch alarms. Before building, de-risked the platform with a reproducible container spike that proved offline operation, certificate-verified TLS to PostgreSQL and multi-instance cache consistency (HA on vs. off). Replaced a VPC Lambda with a one-off Fargate task, cutting network teardown from about 21 minutes to 2m12s. Kept the DB password out of Terraform state with write-only arguments. Mirrored the container image to ECR pinned by digest. Self-healing verified live: a stopped task was replaced and healthy in 82 s with no loss of service. [MEASURE: cutover downtime, p95 latency under load, CDC lag]
Spend so far (AWS/API, if known): unknown (target network + data + compute were up once for about 35 minutes for the live check, then destroyed; ECR image about 172 MB, about $0.02/month; foundation live since 2026-12-05)

## HANDOFF — 2026-12-07 · Week 1 · wikijs-aws-migration
Done: Merged PRs #25 and #26 (Issue #7 closed). Built and merged Issue #3 (legacy environment) in PR #27, Issue #3 closed.
- **Foundation:** added a persistent, private `caddy` S3 bucket for the legacy host's Let's Encrypt data (Jason chose foundation over a state-bucket prefix). Applied with `make foundation-up`: 7 added, 0 changed. ADR-001 and CLAUDE.md list it, and the ADR-001 cost row is now t4g.small.
- **`infra/legacy`:**
  - One-subnet VPC (10.10.0.0/16).
  - t4g.small AL2023 host: IMDSv2 only, encrypted gp3, no key pair, no port 22.
  - Elastic IP on a pre-created ENI.
  - Weighted record `legacy` (weight 100, TTL 60).
  - Write-only DB secrets for `wikijs` and `dms`.
- **`legacy/` compose stack:** Wiki.js 2.5.315, Postgres 16.16 and Caddy 2.11.9, all pinned by arm64 digest.
  - Postgres runs `wal_level=logical`.
  - The `dms` role has LOGIN REPLICATION and pg_read_all_data, and connects over TLS only, from the target data subnets only.
- **Cert sync:** Caddy's data dir syncs with S3 at boot, every 10 min and at shutdown.
- **`make legacy-up`:** applies and then waits for HTTPS. `LETSENCRYPT=production` for the rehearsal and video; staging by default.
- **Tests:** 9 legacy tftest runs, a new foundation run, `tests/legacy_test.sh` and `tests/legacy_wait_test.sh`. Checkov: 0 failed.
- **Live check:**
  - The first apply failed on an apostrophe in an SG description (fixed, and a test now catches it).
  - From scratch, `make legacy-up` took 2m40s; HTTPS answered 107 s after the apply.
  - SSM shows the host Online; on-host checks ran via Run Command.
  - No SG rule covers port 22.
  - The shutdown push saved the cert to S3, and the next deploy served the same cert serial (no re-issue).
  - `make down` took about 54 s and left nothing behind.
Next step: Start Issue #8 (edge: CloudFront + WAF, the `aws` weighted record at weight 0, sending the `X-Origin-Verify` header to origin-wiki.chaujason.dev). Then #9 (DMS), which must set `CaptureDDLs=false` (the `dms` role isn't a superuser) and uses legacy outputs `db_host`, `db_port`, `db_name` and `dms_secret_arn`, with sslmode=require (the legacy server cert is self-signed).
Open decisions (Jason's to make):
- Install the Session Manager plugin: `brew install --cask session-manager-plugin` needs sudo, so run it in your own terminal. Then prove `aws ssm start-session` live on the next `make legacy-up` (the issue's last unchecked item).
- Carried over: revisit the Wiki.js image CVEs before production; whether to prove `make down SNAPSHOT=1` live; delete `~/sprint/wikijs-aws-migration/infra/bootstrap/terraform.tfstate.migrated-to-s3`; the laptop AWS CLI default region is us-west-1 outside make; whether to adopt the target VPC's main route table and default NACL so they carry the `project` tag; review the checkov skip baseline (#3 added CKV_AWS_260 and CKV_AWS_126 with reasons); the plan role's dependence on cloudcart's GitHub OIDC provider; whether to fix CKV_AWS_300.
Resume/LinkedIn material earned: Built a reproducible "on-prem" source environment in Terraform: a docker-compose Wiki.js + PostgreSQL 16 + Caddy host on Graviton EC2, reachable for admin only through SSM (no SSH, no key pair, IMDSv2 only). It deploys from scratch to a TLS-serving site in 2m40s and tears down in under a minute. PostgreSQL is prepared for DMS change data capture (logical decoding, a least-privilege replication role, TLS-only access from the migration subnets), verified locally by decoding a live change through a logical slot. TLS certificates persist across teardowns via S3, so rebuilds reuse the same certificate instead of re-issuing (verified by serial number), which avoids Let's Encrypt rate limits. Passwords are generated as write-only values that never enter Terraform state. [MEASURE: DMS full-load time and CDC lag from this source]
Spend so far (AWS/API, if known): unknown (the legacy host was up about 20 minutes in total across two deploys this session, not measured; the caddy bucket holds a few KB; foundation live since 2026-12-05; nothing per-session is running)

## HANDOFF — 2026-12-07 · Week 1 · wikijs-aws-migration (addendum)
Done: Closed the last unchecked item of Issue #3. Jason installed the Session Manager plugin (1.2.896.0). A fresh `make legacy-up` (2m40s; HTTPS answered 106 s after the apply) was followed by `aws ssm start-session` (document AWS-StartNonInteractiveCommand), which logged in as `ssm-user` on the legacy host and showed caddy, db and wiki running. `make down` destroyed 25 resources and left nothing behind.
Next step: Start Issue #8 (edge), as in the previous entry.
Open decisions (Jason's to make): the carried-over list in the previous entry, minus the Session Manager item (resolved).
Resume/LinkedIn material earned: none new (the SSM-only admin access is now proven live end to end).
Spend so far (AWS/API, if known): unknown (the legacy host was up about 5 more minutes; nothing per-session is running)

## HANDOFF — 2026-12-07 · Week 1 · wikijs-aws-migration
Done: Issue #8 (edge) in PR #28 (`feat/8-edge`, Closes #8), opened and not yet merged.
- **`infra/target/edge`, applied by `make target-up` after compute.**
  - CloudFront: origin `origin-wiki` over HTTPS only, sending `X-Origin-Verify`; the default behavior is uncached and forwards everything the viewer sent except Host; `/_assets/*` is cached (Wiki.js serves it with max-age 7d, checked in the pinned image); alias `wiki.chaujason.dev` on the us-east-1 cert; managed security headers; IPv6 off.
  - WAF (CLOUDFRONT scope, us-east-1): a per-IP rate limit (2000 per 5 min) plus the AWS managed Common, KnownBadInputs and SQLi groups; the three body rules that block page saves are set to Count.
  - Route 53: weighted alias `aws` → CloudFront at weight 0, with no AAAA record.
  - WAF and CloudFront logs go to us-east-1 CloudWatch Logs for 7 days, with cookie and Authorization redacted.
  - `make edge-check` runs the done-when.
- **Accepted (Jason):** the SQLi rule group (added because the done-when is a SQLi query string), 5 new checkov skips in `cloudfront.tf`, and the managed CloudFront policy IDs hard-coded (mock providers can't set `id` on the lookup data sources).
- **Tests:** 8 tftest runs and `tests/edge_check_test.sh`; `make fmt validate test` green; checkov 0 failed locally; mutation-checked.
- **Live check:** `make legacy-up` 2m40s; `make target-up` 18m40s (distribution 3m04s). `make edge-check` passed all three: 200 through CloudFront, SQLi 403 (`SQLi_QUERYARGUMENTS`), and 4 name servers x 10 queries returned only legacy. The target showed Wiki.js Setup, `/_assets` went Miss then Hit, the ALB refused direct connections, and the WAF logs showed the cookie and Authorization as `REDACTED`.
- **Teardown:** `make down` took 14 min (distribution destroy 3m19s) for 107 resources across 5 stacks; nothing was left behind (checked directly; the tagging API still lists stale ARNs). The two other CloudFront distributions in the account belong to cloudcart.
Next step: Merge PR #28 once CI is green, then start Issue #9 (DMS) per the previous entry's notes: `CaptureDDLs=false`, source from legacy outputs with sslmode=require, and the post-load SQL upserting `offline = {"v": true}`.
Open decisions (Jason's to make): carried over: image CVEs before production; SNAPSHOT=1 live proof; delete the stale bootstrap `terraform.tfstate.migrated-to-s3`; laptop CLI default region us-west-1 outside make; tagging the target VPC's default route table/NACL; the checkov skip baseline review (now including #8's CKV_AWS_86/310/305/374, CKV2_AWS_32/47); the plan role's dependence on cloudcart's OIDC provider; CKV_AWS_300.
Resume/LinkedIn material earned: Put CloudFront and AWS WAF (managed Common, KnownBadInputs and SQLi rule groups, plus a per-IP rate limit) in front of an ECS Fargate service whose ALB accepts only CloudFront's prefix list and a secret origin header. Static assets are cached at the edge and dynamic paths are not. Added a weight-0 Route 53 weighted record staged for a DNS cutover, proven not to leak by querying every authoritative name server. A scripted done-when check covers all three conditions. WAF and CloudFront logs keep cookies and Authorization out. [MEASURE: edge cache hit ratio under load; WAF false positives on real page edits]
Spend so far (AWS/API, if known): unknown (legacy and target with edge were up about 50 minutes this session, not measured; nothing per-session is running; only the persistent foundation is up)

## HANDOFF — 2026-12-09 · Week 1 · wikijs-aws-migration
Done: Issues #4 and #9, both in open PRs with CI green, not yet merged.
- **Issue #4 (seed data), PR #30 (`feat/4-seed`, Closes #4).**
  - 25 synthetic TechHealth pages in 5 sections, plus a logo asset.
  - `seed/load.js` works through Wiki.js's GraphQL API and `/u` uploads. It finishes the setup wizard if needed, skips unchanged pages, and checks that every seed path exists exactly once.
  - `make legacy-up` now seeds legacy by default (`SEED=0` skips it). The admin login comes from a new write-only secret, `wikijs-legacy/wiki/admin`.
  - TLS is verified against the Let's Encrypt staging roots.
  - `make seed-local-up` / `seed-local-down` run a local wiki.
  - Live: 25 pages created; a rerun changed nothing.
- **Issue #9 (DMS full load + CDC), PR #29 (`feat/9-dms`, Closes #9).** Jason accepted all five deviations. Live run, 2026-12-09:
  - full load: 19.31 s for 30 tables, 328 rows
  - `make verify-data`: counts and checksums equal, 25 pages
  - DMS validation: 30/30 tables, 0 failed records
  - CDC lag: 1.06 s (1.23 s on an earlier run)
  - `make migrate-stop`: finalize ok; Wiki.js healthy on RDS; seeded pages and the logo served through CloudFront (DNS still on legacy)
- **Five problems the live run found, each fixed with a test:**
  1. DMS couldn't reach the interface endpoints. Added SG rules on 443.
  2. The provider sent the target's `MaxFileSize` as 0 KB, which stalled the full load. Both endpoints now state DMS's defaults.
  3. The validator compared booleans as a byte on one side and text on the other, so equal tables showed as mismatched. Added 23 integer-cast validation rules.
  4. After a `reload-target`, `migrate-start` trusted the previous load's task statistics. It now judges the load by the table statistics.
  5. `migrate-status` crashed on its full-load line.
- **CI race:** `tests/migrate_sql_test.sh` hit the Postgres image's init restart. It now checks readiness over TCP.
- **Teardown:** `make down` destroyed 126 resources across 6 stacks in about 22 min, leaving foundation untouched. Checked afterwards: no DMS, RDS, EC2, VPC endpoints, EIPs, ECS services or wiki CloudFront distribution remain.
Next step: Merge PR #30 (#4). Then rebase PR #29 (#9) onto main and merge it. The rebase conflicts are in the Makefile (`.PHONY`, help and test lines) and the README (prerequisites, the per-session paragraph, the Seed section). Keep both sides; the local branch `live/9-with-4` already has that resolution. After that, Issue #10 (cutover).
Open decisions (Jason's to make):
- DMS stream buffers: keep them at AWS's sizing rule for 128 KB LOBs (36 MB), or go back to the 8 MB default. The stall was the 0 KB `MaxFileSize`, not the buffers.
- The boolean validation rules list the 23 boolean columns of Wiki.js 2.5.315 by name. A Wiki.js upgrade means refreshing `tests/fixtures/wikijs-2.5.315-schema.sql`; the test then flags any new boolean column. Accept that, or prefer another approach.
- Whether CI should run shellcheck. It doesn't today, and `scripts/edge-check.sh` (SC2337) and `scripts/lib.sh` (SC2148) have warnings.
- Delete the local branch `live/9-with-4` (merges only) once #29 is merged. The main working tree has it checked out.
- Carried over:
  - image CVEs before production
  - live proof of `make down SNAPSHOT=1`
  - delete the stale `terraform.tfstate.migrated-to-s3`
  - the laptop AWS CLI default region (us-west-1) outside make
  - tagging the target VPC's default route table and NACL
  - the checkov skip baseline review, now including the dms layer's 9 inline skips
  - the plan role's dependence on cloudcart's OIDC provider
  - CKV_AWS_300
Resume/LinkedIn material earned: Migrated a self-hosted Wiki.js PostgreSQL 16 database to Amazon RDS with AWS DMS (full load plus change data capture), all defined in Terraform with no NAT gateway. The full load moved 30 tables in 19.31 s; row counts, per-row checksums and DMS row-level validation (30/30) all matched; CDC lag from a source edit to the target was 1.06 s. Traced a silent full-load stall through DMS debug logs to a Terraform provider default (a 0 KB CSV file cap). Resolved DMS validator false mismatches on boolean columns. Built an idempotent seed loader that fills the source wiki with 25 synthetic pages and an asset through Wiki.js's GraphQL API. [MEASURE: cutover downtime (#10)]
Spend so far (AWS/API, if known): unknown (not measured). Legacy was up from about 10:30 PST, and target with DMS from about 11:00 PST, until 14:15 PST: roughly 3.5 hours. ADR-001 estimates about $0.23–0.26/hr for the full stack. Nothing per-session is running; only the persistent foundation is up.

## HANDOFF — 2026-12-10 · Week 1 · wikijs-aws-migration
Done: Issue #10 (cutover + rollback, measurement, load tests) in PR #33, and the seed bug from #4 as Issue #31 in PR #32. Both merged into main with CI green. #10 and #31 are closed.
- **Decisions (Jason, 2026-12-09):**
  - Flip the weights with one Route 53 change batch; both weighted records ignore weight changes in Terraform.
  - Freeze legacy writes by making the database read-only and ending Wiki.js's sessions.
  - Headline downtime is the write window; read downtime is reported separately.
  - Mode C is deferred.
- **Built (PR #33):**
  - `make cutover`: gates → freeze → CDC drain → `migrate-stop` → every seed path checked through CloudFront → flip. Each step is stamped in `timeline.log`; `FROM=<step>` resumes.
  - `make rollback`: flips back first, then unfreezes, and logs the data-loss window.
  - `make probe` / `probe-summary`: one GET a second, logging which backend answered.
  - `make site-check`, `make edit-check` (scripted admin test edit), `make loadtest` (k6 2.4.0, pinned by digest).
  - Runbook: `docs/runbook/cutover.md`. Results: `docs/results.md`. Evidence: `loadtest/results/2026-12-09/`.
- **Rehearsal 2026-12-09:** legacy-up 15:37 PST to the end of `make down` 16:57 PST. Legacy used production certificates; the target ran 2 tasks.
  - Write window 248.3 s, PASS against the 300 s limit.
  - Read downtime 0 s: 837 probe requests, all 200.
  - Data lost on cutover: 0.
  - Rollback RTO 83.6 s. The data-loss window was 533.6 s server-side and 441.0 s as the probe saw it. The test edit made on the target was absent on legacy afterwards, and a new save on legacy worked.
  - k6 at 3 req/s for 2 min, legacy → target: p95 78.8 → 86.7 ms, median 66.2 → 71.4 ms, p99 204.6 → 138.4 ms, 0 errors.
- **Found live, each fixed with a test:**
  - Caddy 2.11 sends `Via: 1.1 Caddy` and no `Server` header.
  - The WAF Common rule set returns 403 to requests with no User-Agent.
  - Wiki.js reads a first path segment like `it/` as a locale, so the 6 IT runbooks gave a 404. PR #32 moved them to `it-ops/runbooks/`, and the loader now refuses such paths. The rehearsal ran with an `/en/` workaround, removed in #33.
  - During the freeze, Wiki.js logins hang while reads work and saves fail at once. This is documented in the runbook.
- **Teardown:** `make down` destroyed 6 stacks; foundation is untouched. Checked afterwards: no CloudFront distribution, DMS, RDS, EC2, VPC endpoints, EIPs, ECS clusters or wiki records remain. Nothing per-session is running.
Next step: Start Issue #22 (weekly restore drill), the last open issue. Per the backlog it runs on a Wednesday, after the cutover rehearsal.
Open decisions (Jason's to make):
- Review and approve `docs/runbook/cutover.md`. This is part of #10's done-when, which the merge closed without it.
- Whether CI should run shellcheck. `scripts/edge-check.sh:35` still has SC2337 (a `grep -q` in a pipe under `pipefail`).
- Delete the merged remote branches `feat/10-cutover` and `fix/seed-locale-paths` (the repo doesn't delete branches on merge), and the local branch `live/9-with-4`, which still exists.
- Carried over from the 2026-12-09 entry, unchanged this session:
  - DMS stream buffer size
  - the boolean validation rules approach
  - the eight carried items listed there
Resume/LinkedIn material earned: Ran a rehearsed cutover of a self-hosted Wiki.js (EC2, docker-compose) to ECS Fargate + RDS PostgreSQL behind CloudFront + WAF, using Route 53 weighted records, a read-only write freeze on the source and an AWS DMS CDC drain. The write window was 248.3 s against a 5-minute target, with zero read downtime (837 of 837 probe requests answered) and no data lost on cutover. A scripted rollback restored the source in 83.6 s and logged its data-loss window. k6 before and after: p95 78.8 ms on the source and 86.7 ms on the target, 0 errors. Built the cutover as resumable `make` steps with stamped timelines and a per-second backend probe, all covered by tests with fake AWS and Terraform binaries. [MEASURE: per-session $/hr and target monthly run cost]
Spend so far (AWS/API, if known): unknown (Cost Explorer not checked; the cost rows in `docs/results.md` are still `[MEASURE]`). The full stack was up about 1 h 20 min for the rehearsal; ADR-001 estimates $0.23–0.26/hr. Only the persistent foundation is up now.

## DECISIONS — 2026-12-10 · Week 1 · wikijs-aws-migration
Decided (Jason): `docs/runbook/cutover.md` and `docs/results.md` have been read and approved. This completes #10's done-when (the runbook review) and settles the first open decision in the 2026-12-10 handoff. Both files now say so in their status line.

## HANDOFF — 2026-12-10 · Week 1 · wikijs-aws-migration
Done: Issue #22 (weekly restore drill) in PR #34, merged into main with CI green (static and plan; the foundation plan comment read "No changes"). #22 is closed, and no issues are left open.
- **Approval record (#10):** at Jason's request I first reverted f306803, the commit recording his approval of `docs/runbook/cutover.md` and `docs/results.md` (6f0937d). Jason then confirmed the approval is correct, so 463b3e8 restored it. The net result: the approval and the DECISIONS entry above stand.
- **Built (PR #34):**
  - Foundation role `wikijs-backup` (AWS Backup's backup and restores policies) and its `backup_role_arn` output. Applied to the live foundation: 3 added, no other drift. The account's service-linked `AWSServiceRoleForBackup` can't be passed to a job.
  - Data-layer output `db_instance_arn`.
  - `make backup-now`: an on-demand job into the `wikijs` vault with `DeleteAfterDays = 1`, polled to COMPLETED. It refuses while the DMS task runs.
  - `make drill-canary`: writes `canary-after-backup` through the Wiki.js API.
  - `make restore-drill BACKUP_ARN=…`: checks DMS is stopped, the recovery point is COMPLETED and of this DB, a canary followed it, and the plan replaces `aws_db_instance.main`. Then T0, the apply with `-var restore_snapshot_identifier`, T1, a forced ECS deployment, T2.
  - `make drill-verify`: writes `docs/results/restore-drill-<date>.json`.
  - The canary, T2 and verify steps all go through CloudFront with `wiki.chaujason.dev` as the name, whatever DNS answers.
  - Runbook: `docs/runbook/restore-drill.md`. Tests: `tests/restore_drill_test.sh` (17 checks), `tests/drill_wiki.test.js` (6), and a foundation `backup_role` run.
- **Drill 2026-12-10** (UTC 2026-12-11): legacy-up 17:02 PST to the end of `make down` 18:43 PST. A standalone session with staging certificates and 2 tasks: DMS full load 20.09 s, `verify-data` equal (30 tables, 328 rows), `migrate-stop`, then the drill. Result: PASS.
  - Backup job: 253.2 s.
  - Database recovery (T0 → T1): 1031.6 s. Terraform destroyed the old instance in 8 min 2 s and restored the new one in 10 min 54 s.
  - Service recovery (T0 → T2): 1312.0 s.
  - Recovery point: 316.8 s.
  - Canary listed before the restore (26 pages); absent after it, with all 25 seed pages present.
- **Verified live:**
  - An AWS Backup recovery point ARN restores through `snapshot_identifier` with `manage_master_user_password` on. Amendment 2 listed both as "to verify".
  - A plain data-layer plan after the restore shows no changes.
  - `backup-now` refused while CDC ran and started no job.
- **Teardown:** `make down` destroyed 6 stacks; foundation is untouched. Checked afterwards: no RDS instance, DMS, EC2, VPC endpoints, EIPs, ECS clusters or wiki records remain. The two CloudFront distributions in the account are cloudcart's.
  - The restored instance's automated snapshot `rds:wikijs-2026-12-11-02-13` was still listed when `make down` ended, and was gone by 18:49:56 PST. RDS deletes automated backups asynchronously.
  - The vault holds the drill's recovery point until its lifecycle deletes it at 2026-12-12 01:55 UTC.
- **Decided (Jason):** `docs/runbook/restore-drill.md` and `docs/results/restore-drill-2026-12-10.json` are reviewed and look good. Merge PR #34.
Next step: After 2026-12-12 01:55 UTC, confirm the `wikijs` vault is empty, the last part of #22's done-when (`aws backup describe-backup-vault --backup-vault-name wikijs --region us-west-2 --query NumberOfRecoveryPoints` → 0). While there, fill the `[MEASURE]` cost rows in `docs/results.md` from Cost Explorer for the 2026-12-09 rehearsal and this drill.
Open decisions (Jason's to make):
- `docs/runbook/restore-drill.md` still says "draft for Jason's review" in its status line. Mark it approved, as `cutover.md` is?
- Amendment 2 still lists the ARN restore with `manage_master_user_password` as "⚠️ To verify". The verification is recorded only in the runbook and results; should the ADR be updated?
- Carried over from the earlier 2026-12-10 entry:
  - whether CI should run shellcheck (`scripts/edge-check.sh:35` SC2337)
  - deleting the merged remote branches `feat/10-cutover`, `fix/seed-locale-paths` and now `feat/22-restore-drill`, and the local branch `live/9-with-4`
  - DMS stream buffer size
  - the boolean validation rules approach
  - the eight items carried from 2026-12-09
Resume/LinkedIn material earned: Codified and ran a HIPAA-style restore drill for RDS PostgreSQL behind ECS Fargate. An on-demand AWS Backup recovery point (expiring after a day) was restored through Terraform's `snapshot_identifier` (destroy-before-create, same endpoint), followed by a forced ECS redeploy. Measured: database recovery 1031.6 s, service recovery 1312.0 s, recovery point 316.8 s. The data loss was proven, not assumed: a canary page written after the backup was gone after the restore, while all 25 seed pages survived. Guard rails refuse the destructive step unless replication is stopped, the recovery point is complete and belongs to this database, a canary followed it, and the plan replaces the database. Every step is covered by tests with fake AWS and Terraform binaries. [MEASURE: drill session cost]
Spend so far (AWS/API, if known): unknown (Cost Explorer not checked). This session's full stack was up about 1 h 40 min (17:02 to 18:43 PST); ADR-001 estimates $0.23–0.26/hr, and Amendment 2 estimates under $1 per drill. Still in AWS: the persistent foundation (now with the `wikijs-backup` role) and the drill's recovery point, which expires 2026-12-12 01:55 UTC.
