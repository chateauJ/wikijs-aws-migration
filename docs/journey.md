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
