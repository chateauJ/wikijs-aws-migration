# wikijs-aws-migration
Purpose: Replatform TechHealth Inc.'s (fictional) self-hosted Wiki.js from one EC2 host (docker-compose) to ECS Fargate + RDS PostgreSQL on AWS, with under 5 minutes of cutover downtime.
Owner/designer: Jason Chau. Implement the ADRs in docs/adr; don't change architecture without asking.
Stack: Terraform, AWS (us-west-2, 2 AZs), ECS Fargate + ECR, ALB, RDS PostgreSQL, DMS (full load + CDC), CloudFront + WAF, Secrets Manager, SSM Session Manager, CloudWatch, AWS Backup, Wiki.js, Docker.
Commands: build `<tbd>` · test `<tbd>` · lint `terraform fmt -check && terraform validate` · deploy `<tbd>` · destroy `<tbd>`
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

## Project facts (from ADR-001 and the 7R assessment)
- 7R decision: Replatform. Legacy: docker-compose Wiki.js + Postgres on one EC2 host.
- Private subnets for Fargate, RDS and DMS; VPC endpoints instead of NAT; no SSH, SSM only.
- Security group chain: CloudFront prefix list -> ALB:443 -> Fargate:3000 -> RDS:5432.
- RDS single-AZ is a deliberate dev/demo trade-off. Multi-AZ is the production recommendation.
- Environments are torn down after each session; secrets use `recovery_window_in_days = 0`.
