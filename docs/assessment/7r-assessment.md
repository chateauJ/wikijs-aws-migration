# 7R Migration Assessment — TechHealth Inc. Clinical Knowledge Base

**Status:** Draft (Jason Chau, designer) · **Date:** 2026-12-05 · **Related:** ADR-001

## 1. Customer and scope
TechHealth Inc. is a healthcare technology provider (fictional). Its staff use a self-hosted **Wiki.js** knowledge base for clinical SOPs, IT runbooks, onboarding guides and compliance policies. It runs on docker-compose on a single EC2 host with a co-located PostgreSQL container. Everything is managed by hand: there's no IaC, no audit trail and no repeatable environments.

**Data classification:** internal and confidential. **No PHI is stored in the wiki, by policy.** Even so, the target is built on HIPAA-eligible services and patterns (encryption at rest and in transit, audit logging, least privilege), so the same platform could later host PHI-adjacent workloads under a BAA.

## 2. Business requirements
| # | Requirement | How we'll verify it |
|---|---|---|
| R1 | Version-controlled infrastructure | All resources in Terraform; changes go through pull requests |
| R2 | Auditability | CloudTrail for API activity; Git history for infrastructure changes |
| R3 | Network security | No public compute or DB; only the ALB and CloudFront are internet-facing; WAF |
| R4 | Reproducible environments | Rebuild from code + seed loader + DMS run (no snapshot): `make down` and the up targets recreate the environment |
| R5 | Cutover downtime under 5 minutes | Timed cutover rehearsal on video: `[MEASURE: actual downtime]` |
| R6 | Low run cost | Nightly teardown; VPC endpoint spend ≤ $5/month |

## 3. Workload inventory and 7R decision
| Component | Current state | Decision | Target |
|---|---|---|---|
| Wiki.js app | Docker container on EC2 | **Replatform** | ECS Fargate (image in ECR), behind an ALB |
| PostgreSQL | Container on the same EC2 host | **Replatform** | Amazon RDS for PostgreSQL, moved with DMS (full load + CDC) |
| Host OS / patching | Done by hand over SSH | **Retire** | Gone: Fargate and RDS take over host patching; access through SSM only |
| Legacy EC2 host | Single instance | **Retire** (after a rollback window) | Decommissioned after sign-off |
| Seed / content | Lives only on the server | **Relocate** (as data) | Migrated by DMS; synthetic seed scripts in Git |

## 4. Why Replatform (and why not the other Rs)
- **Replatform (chosen):** the app code doesn't change. We swap the platform under it: container host → Fargate, self-managed Postgres → RDS. That removes host and DB patching and adds managed backups and autoscaling, with little migration risk.
- **Rehost (rejected):** lifting the EC2 host as-is (for example, with AWS MGN) is the fastest option, but it keeps the patching burden, the single point of failure and the manual operations TechHealth wants to get rid of.
- **Refactor (rejected):** Wiki.js is a third-party product. Rewriting it as serverless isn't feasible and adds no business value.
- **Repurchase (considered):** a SaaS wiki (Confluence, for example) would work, but it brings vendor lock-in, per-seat cost and data residency questions. That's out of scope for this engagement.
- **Retain (rejected):** leaving it as is fails R1–R4.

## 5. Shared responsibility after migration
- **AWS:** Fargate hosts, RDS engine patching, physical security, managed service availability.
- **TechHealth:** IAM, security groups, container image vulnerabilities and updates, Wiki.js configuration, encryption settings, backup policy, access reviews.

## 6. Risks
| Risk | Mitigation |
|---|---|
| Wiki.js needs outbound internet (update checks, locales) | Spike: run it in a private subnet with no egress and confirm it works; disable update checks |
| DMS change data capture (CDC) needs logical replication on the source | Set `wal_level=logical` and replication slots in the legacy Postgres config |
| Writes during cutover | Freeze writes (read-only/maintenance) → wait for CDC lag = 0 → switch → unfreeze |
| Cost overrun | Nightly teardown, AWS Budgets alert at $50, no NAT Gateway |
