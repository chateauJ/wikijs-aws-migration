# wikijs-aws-migration

[![ci](https://github.com/chateauJ/wikijs-aws-migration/actions/workflows/ci.yml/badge.svg)](https://github.com/chateauJ/wikijs-aws-migration/actions/workflows/ci.yml)

## Problem
## Constraints
## Architecture
<diagram>
## Key decisions
<links to docs/adr>
## Results
<real, measured numbers>
## Cost
## What I'd change

## Setup (one time)
Prerequisites: Terraform >= 1.11, AWS CLI authenticated to the account, `make`, [`crane`](https://github.com/google/go-containerregistry/tree/main/cmd/crane) (`brew install crane`), Node.js >= 20 and Python 3 (for `make test`). Docker (for example Colima) to rerun the Wiki.js spike, for `make loadtest` (k6 runs from the pinned `grafana/k6` image) and for the tests in `make test` that run real Wiki.js and Postgres containers (they skip without Docker locally; CI requires it).

1. **Domain.** Register `chaujason.dev` by hand in Route 53. The registrar creates the hosted zone; Terraform imports it into `infra/foundation` and never creates or destroys it.
2. **Account budget.** The account-wide $50 alert ("My Monthly Cost Budget") is kept outside Terraform. `make foundation-plan` fails if it is missing.
3. **Alert email.** `cp infra/foundation/terraform.tfvars.example infra/foundation/terraform.tfvars` and set `alert_email` (the file is gitignored).
4. **Foundation.** `make foundation-up` creates the state bucket (`infra/bootstrap`) if it is missing, writes `backend.hcl`, then plans and applies `infra/foundation`. On a fresh account, bootstrap applies once with a temporary local backend, then migrates its own state into the bucket (`bootstrap/terraform.tfstate`), so any clone works with no local state file.
5. **Confirm the SNS subscription** from the email AWS sends, or alerts are not delivered.
6. **Activate the `project` cost allocation tag** in Billing → Cost allocation tags once it appears (after the first tagged resources exist). It takes up to 24 hours. Until then the $5 VPC endpoint budget, which filters on that tag, shows $0.

7. **CI (one time, after the foundation applies the plan role).** In GitHub → Settings → Secrets and variables → Actions, set the repository variables `AWS_PLAN_ROLE_ARN` (`terraform -chdir=infra/foundation output -raw github_plan_role_arn`), `STATE_BUCKET`, `HOSTED_ZONE_ID`, and the secret `ALERT_EMAIL`. PRs then run fmt/validate/tflint/checkov/guards/tests and post a foundation plan comment. CI never applies.
8. **Mirror the Wiki.js image.** `make mirror-image` copies the pinned image (`WIKIJS_TAG`/`WIKIJS_DIGEST` in the Makefile, linux/arm64) into the foundation ECR repo; Fargate has no NAT, so it can't pull from Docker Hub. Run it again only when the pin changes (rerun `scripts/wikijs-spike/run.sh` first; notes in `docs/notes/wikijs-spike.md`).

## Per session
`make target-up` (add `MIN_TASKS=2` for the rehearsal or video) applies the network, the data layer, runs the one-off `db-bootstrap` task (it creates the Wiki.js DB role; rerun it alone with `make db-bootstrap`), then the compute layer, which waits until the tasks are healthy, and last the edge layer: CloudFront + WAF, and the `aws` weighted record at weight 0, so public DNS still answers with legacy only. With legacy up too, `make edge-check` proves the edge: the target answers through CloudFront, a SQLi query string gets a 403, and every authoritative name server returns only the legacy IP. With legacy up, `make target-up` also applies the DMS layer (task created stopped; `DMS=0` skips it). The migration then runs as `make migrate-start` (parks target Wiki.js, empties RDS, full load, then CDC), `make verify-data` (row counts and checksums, legacy vs. RDS), `make cdc-lag` (edit a page on legacy, time until it is on RDS), `make migrate-status` (task, tables, CDC latency) and `make migrate-stop` (stops CDC, restores constraints, syncs sequences, sets offline mode, restarts Wiki.js); see `docs/notes/dms-migration.md`. `make legacy-up` ends by seeding legacy (`make seed`, see below; `SEED=0` skips it). The cutover and rollback (ADR-002 mode A) follow `docs/runbook/cutover.md`: `make probe` (one request a second, logging which backend answered), `make loadtest LABEL=legacy|target` (k6 in Docker), `make cutover` (gates, write freeze, CDC drain, `migrate-stop`, a check through CloudFront, one Route 53 change batch), `make site-check`, `make edit-check` (a scripted admin save, or a check that it's gone), `make probe-summary` (write window and read downtime) and `make rollback`; evidence goes to `loadtest/results/<date>/` and numbers to `docs/results.md`. The weekly restore drill (ADR-001 Amendment 2) follows `docs/runbook/restore-drill.md`, once DMS is stopped: `make backup-now` (an on-demand AWS Backup job into the foundation vault, deleted after a day), `make drill-canary` (a page written after the backup), `make restore-drill BACKUP_ARN=<recovery point>` (Terraform replaces RDS from it, then a forced ECS deployment; T0, T1, T2) and `make drill-verify` (seed pages present, canary absent; writes `docs/results/restore-drill-<date>.json`). `make down` destroys everything per session; foundation and the mirrored image stay.

## Seed content
`seed/pages` holds 25 synthetic pages (clinical SOPs, IT runbooks, HIPAA training, onboarding, on-call) and `seed/assets` a logo; every page carries the "SYNTHETIC — TechHealth Inc. (fictional)" banner and uses role titles only. `make seed` loads them through the Wiki.js GraphQL API, creating or updating each page by path, so running it again changes nothing.
- **Legacy** (default, and the end of `make legacy-up`): a freshly built host is still in its setup wizard, so `make seed` finishes it with the admin login that `infra/legacy` keeps in Secrets Manager (`wikijs-legacy/wiki/admin`, user `admin@techhealth.example`), then loads the content. It connects to the host's IP directly and verifies its certificate, a staging one against `seed/letsencrypt-staging-roots.pem`. The same login works on the target after the DMS migration.
- **Local, no AWS:** `make seed-local-up` (Wiki.js + Postgres in Docker, logins generated into the gitignored `seed/.local.env`), `make seed WIKI_URL=http://localhost:3000`, `make seed-local-down`.
- **Any other Wiki.js:** `make seed WIKI_URL=... WIKI_API_KEY=...` with a key from Administration → API Access.

Page format and rules: `seed/README.md`.

## Stacks
| Stack | State | Lifecycle |
|---|---|---|
| `infra/bootstrap` | S3 (its own bucket, `use_lockfile`) | persistent: remote-state bucket |
| `infra/foundation` | S3 (`use_lockfile`) | persistent: imported zone, ACM certs, ECR, CloudTrail, Backup vault, SNS, DMS roles, endpoint budget |
| `infra/legacy`, `infra/target/*` | S3 | per session; `make down` destroys them and refuses to touch foundation |

Notes: the SNS alerts topic is not KMS-encrypted, because Budgets and CloudWatch can't publish to a topic using the AWS managed `aws/sns` key and ADR-001 rules out customer-managed keys. Alerts carry no sensitive data.
