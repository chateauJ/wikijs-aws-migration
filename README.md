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
Prerequisites: Terraform >= 1.10, AWS CLI authenticated to the account, `make`.

1. **Domain.** Register `chaujason.dev` by hand in Route 53. The registrar creates the hosted zone; Terraform imports it into `infra/foundation` and never creates or destroys it.
2. **Account budget.** The account-wide $50 alert ("My Monthly Cost Budget") is kept outside Terraform. `make foundation-plan` fails if it is missing.
3. **Alert email.** `cp infra/foundation/terraform.tfvars.example infra/foundation/terraform.tfvars` and set `alert_email` (the file is gitignored).
4. **Foundation.** `make foundation-up` creates the state bucket (`infra/bootstrap`) if it is missing, writes `backend.hcl`, then plans and applies `infra/foundation`. On a fresh account, bootstrap applies once with a temporary local backend, then migrates its own state into the bucket (`bootstrap/terraform.tfstate`), so any clone works with no local state file.
5. **Confirm the SNS subscription** from the email AWS sends, or alerts are not delivered.
6. **Activate the `project` cost allocation tag** in Billing → Cost allocation tags once it appears (after the first tagged resources exist). It takes up to 24 hours. Until then the $5 VPC endpoint budget, which filters on that tag, shows $0.

7. **CI (one time, after the foundation applies the plan role).** In GitHub → Settings → Secrets and variables → Actions, set the repository variables `AWS_PLAN_ROLE_ARN` (`terraform -chdir=infra/foundation output -raw github_plan_role_arn`), `STATE_BUCKET`, `HOSTED_ZONE_ID`, and the secret `ALERT_EMAIL`. PRs then run fmt/validate/tflint/checkov/guards/tests and post a foundation plan comment. CI never applies.

## Stacks
| Stack | State | Lifecycle |
|---|---|---|
| `infra/bootstrap` | S3 (its own bucket, `use_lockfile`) | persistent: remote-state bucket |
| `infra/foundation` | S3 (`use_lockfile`) | persistent: imported zone, ACM certs, ECR, CloudTrail, Backup vault, SNS, DMS roles, endpoint budget |
| `infra/legacy`, `infra/target/*` | S3 | per session; `make down` destroys them and refuses to touch foundation |

Notes: the SNS alerts topic is not KMS-encrypted, because Budgets and CloudWatch can't publish to a topic using the AWS managed `aws/sns` key and ADR-001 rules out customer-managed keys. Alerts carry no sensitive data.
