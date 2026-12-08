# wikijs-aws-migration
Purpose: Replatform TechHealth Inc.'s (fictional) self-hosted Wiki.js from one EC2 host (docker-compose) to ECS Fargate + RDS PostgreSQL on AWS, with under 5 minutes of cutover downtime.
Owner/designer: Jason Chau. Implement the ADRs in docs/adr; don't change architecture without asking.
Stack: Terraform, AWS (us-west-2, 2 AZs), ECS Fargate + ECR, ALB, RDS PostgreSQL, DMS (full load + CDC), CloudFront + WAF, Secrets Manager, SSM Session Manager, CloudWatch, AWS Backup, Wiki.js, Docker.
Commands: test `make test` · lint `make fmt validate` · deploy `make foundation-up` (persistent, once), then per session `make legacy-up target-up` · destroy `make down` (legacy + target only, never foundation) · cost `make cost`
Conventions: conventional commits; tests for all new logic.
Progress: see docs/journey.md. When I say "wrap up," or before a session ends, run /handoff.

## Shared rules
- No NAT Gateway.
- Tag every AWS resource `project=wikijs-aws-migration`.
- Keep the AWS Budgets alert in place.
- No secrets in code or in git.
- Synthetic data only; never real names, patients or PHI.
- Conventional commits.
- One Issue per PR (`Closes #N`).
- At the end of every session, remind me to destroy anything that was applied.

## Project facts (see docs/adr/001-target-architecture.md, docs/adr/002-cutover.md, docs/assessment/7r-assessment.md, docs/backlog/w1-issues.md)
- 7R decision: Replatform. Legacy: docker-compose Wiki.js + Postgres + Caddy on one EC2 host (Let's Encrypt staging in dev, production for rehearsal/video).
- Domain `chaujason.dev`: hosted zone is imported, never created. Edge: `wiki.chaujason.dev` via CloudFront (ACM us-east-1); ALB origin `origin-wiki.chaujason.dev`. Cutover per ADR-002: Route 53 weighted, TTL 60, mode A.
- Layout: `infra/bootstrap`, `infra/foundation`, `infra/legacy`, `infra/target/*`, separate state per layer. Foundation (persistent): state bucket, ECR, CloudTrail (mgmt events, locked-down bucket), hosted zone (imported), ACM certs, Backup vault, SNS topic, DMS roles, Caddy cert bucket (legacy TLS, survives rebuilds). `make down` never touches foundation.
- Private subnets for Fargate, RDS and DMS; VPC endpoints instead of NAT; no SSH, SSM only.
- Security group chain: CloudFront prefix list -> ALB:443 -> Fargate:3000 -> RDS:5432.
- Encryption: AWS managed keys (customer-managed KMS is the production recommendation). RDS single-AZ is a dev/demo trade-off.
- No overnight RDS snapshots; weekly restore drill per Amendment 2 (docs/adr/001-amendment-2-restore-drill.md). Rebuild = seed loader + DMS. Secrets use `recovery_window_in_days = 0`.
- Autoscaling: variable `min_tasks` (1 dev, 2 rehearsal/video), max 3. Wiki.js offline/HA spike is in Issue #7.
- Budget: VPC endpoints <= $5/month; W1 total ~ $8-9; account AWS Budgets alert at $50.
