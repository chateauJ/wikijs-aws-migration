# ADR-001: Target architecture for the Wiki.js migration

**Status:** Accepted · **Date:** 2026-12-05 · **Decider:** Jason Chau · **Related:** [7R assessment](../assessment/7r-assessment.md), [ADR-002](002-cutover.md), [Amendment 2: restore drill](001-amendment-2-restore-drill.md), [backlog](../backlog/w1-issues.md)

## Context
TechHealth's knowledge base (see [`docs/assessment/7r-assessment.md`](../assessment/7r-assessment.md)) is being replatformed from a single EC2 host to managed AWS services. Requirements: IaC, auditability, network security, reproducible environments, under 5 minutes of cutover downtime, and a low budget with per-session teardown. No PHI is stored, but the design follows HIPAA-eligible patterns.

## Decision
**Region:** us-west-2 (Oregon) · **AZs:** 2 · **IaC:** Terraform · **Domain:** `chaujason.dev`, registered in Route 53 (one-time annual cost, outside the monthly cap)

| Layer | Choice |
|---|---|
| Network | New VPC; public subnets (ALB only) and private subnets (Fargate, RDS, DMS) in 2 AZs; **no NAT Gateway** |
| Private egress | VPC endpoints: interface endpoints for `ecr.api`, `ecr.dkr`, `logs` and `secretsmanager`; a gateway endpoint for S3 (free). Variable `endpoint_az_count` (1 for dev, 2 for demo) is the main cost lever |
| Legacy link | Legacy VPC ↔ new VPC peering (stands in for a site-to-site VPN or Direct Connect) |
| Legacy host | EC2 running docker-compose (Wiki.js, Postgres, Caddy). Caddy terminates TLS with Let's Encrypt: the **staging** CA in dev, **production** for the rehearsal and video |
| Compute | ECS Fargate service running Wiki.js (pinned image tag in ECR); Service Auto Scaling, target tracking on CPU; variable `min_tasks` (1 in dev, 2 for rehearsal/video), max 3 |
| Load balancing | Internet-facing ALB at origin name `origin-wiki.chaujason.dev` (regional ACM cert), HTTPS between CloudFront and the ALB |
| Data | RDS PostgreSQL, **Single-AZ** `db.t4g.micro`, encrypted with AWS managed keys; on-demand AWS Backup job for the weekly restore drill ([Amendment 2](001-amendment-2-restore-drill.md)) |
| Migration | DMS replication instance (smallest size), full load + CDC from legacy Postgres |
| Edge | `wiki.chaujason.dev` served by CloudFront (ACM cert in us-east-1) + AWS WAF managed rule groups. Cutover per [ADR-002](002-cutover.md): Route 53 weighted records, TTL 60 s, traffic mode A |
| Secrets | Secrets Manager for DB credentials, injected into the task definition |
| Encryption | AWS managed keys (`aws/rds`, `aws/s3`, `aws/secretsmanager`, `aws/backup`).¹ |
| Access | SSM Session Manager only; no SSH keys, no port 22 |
| Audit/Ops | CloudTrail (management events) to a locked-down bucket, CloudWatch logs, alarms and dashboard, weekly RDS restore drill via AWS Backup ([Amendment 2](001-amendment-2-restore-drill.md)) |
| Tagging | `project=wikijs-aws-migration`, `env`, `owner` on every resource |
| Seed data | 25 synthetic pages (clinical SOPs, IT runbooks, HIPAA training policy, onboarding, on-call), loaded by an idempotent loader. No real names, patients or PHI; every page carries a "SYNTHETIC — TechHealth Inc. (fictional)" banner |

¹ A customer-managed KMS key is the production recommendation for a HIPAA-adjacent workload (key-policy control, cross-account snapshot sharing, separation of key admin from key use). It is out of scope here for cost.

**Security groups (chain):** CloudFront prefix list → ALB:443 → Fargate:3000 → RDS:5432. DMS → RDS:5432 and → legacy:5432 over peering. Fargate and DMS → the interface VPC endpoints:443 (Secrets Manager, CloudWatch Logs; ECR for Fargate). Nothing else is open.

```mermaid
flowchart LR
  U[Staff] --> R53[Route 53 weighted] --> CF[CloudFront + WAF] --> ALB
  R53 --> EC2
  subgraph New VPC
    ALB --> ECS[Fargate: Wiki.js]
    ECS --> RDS[(RDS Postgres)]
    ECS -.-> VPCE[VPC endpoints]
    DMS[DMS] --> RDS
  end
  subgraph Legacy VPC
    EC2[EC2: docker-compose Wiki.js + Postgres + Caddy]
  end
  EC2 -- peering --> DMS
```

## Lifecycle and layout
Terraform roots, each with its own state:
- `infra/bootstrap`: the remote-state S3 bucket. Its own state is created locally, then migrated into that bucket.
- `infra/foundation` (persistent, a few dollars a month at most): state bucket, ECR repository, CloudTrail and its locked-down log bucket, the **imported** Route 53 hosted zone (Terraform never creates it), ACM certificates, AWS Backup vault, SNS alerts topic, DMS service roles, and the private bucket that keeps the legacy host's Caddy certificates across rebuilds (Issue #3).
- `infra/legacy` (destroyed per session): legacy VPC, EC2 host, Elastic IP, `legacy` weighted record.
- `infra/target/{network,data,compute,edge,dms}` (destroyed per session): VPC, endpoints, RDS, ECS/ALB, CloudFront/WAF, DMS.

`make down` destroys legacy and target only, never foundation.

**No overnight RDS snapshots; weekly restore drill per [Amendment 2](001-amendment-2-restore-drill.md).** Rebuild = seed loader + DMS run, which doubles as the rehearsal.

## Consequences
- ✅ No public compute or DB; every API call is audited; full rebuild from code.
- ✅ Host and DB patching move to AWS (shared responsibility model; see the assessment).
- ⚠️ **Single-AZ RDS:** an AZ outage takes the DB down, and with no snapshots the recovery path is a rebuild (seed loader + DMS). For production, **Multi-AZ** is recommended (it roughly doubles DB cost). That's a deliberate trade-off for a dev/demo environment.
- ⚠️ **AWS managed keys:** no key-policy control and no cross-account snapshot sharing (see footnote 1).
- ⚠️ **Gotchas of per-session teardown:** Secrets Manager needs `recovery_window_in_days = 0`, or the name collides on rebuild. Customer-managed KMS keys can't be deleted immediately (7-day minimum wait), which is another reason to use AWS managed keys. Let's Encrypt production rate limits apply to repeated rebuilds, hence the staging CA in dev.
- ⚠️ Wiki.js must run without internet egress and with HA mode for more than one task; this is verified by a spike in Issue #7.

## Estimated cost (approximate; verify in the AWS Pricing Calculator)
| Item | ≈ $/hour while up |
|---|---|
| 4 interface endpoints × 2 AZs | 0.08 |
| ALB (+ public IPv4) | 0.03 |
| Fargate (1–2 small tasks) | 0.03–0.05 |
| RDS db.t4g.micro | 0.02 |
| DMS dms.t3.small (smallest class orderable in us-west-2) + 20 GB | 0.04 |
| Legacy EC2 t4g.small (+ public IPv4) | 0.02 |
| WAF (prorated ACL + rules) | 0.01 |
| **Total** | **≈ 0.23–0.26** |

**Budget:** VPC endpoint spend ≤ $5/month; W1 total ≈ $8–9 (about 6 hours a day for 6 days); an account-level AWS Budgets alert at $50. Running 24/7 would be about $180/month, which is why per-session teardown is mandatory.

## Alternatives considered
- **Public subnets + public IPs for Fargate:** about $0.08/hr cheaper, but compute would be reachable from the internet. Rejected for a healthcare customer.
- **NAT Gateway:** about $0.045/hr plus data charges, and it allows open-ended egress. Rejected on cost and on the principle of least egress.
- **Multi-AZ RDS:** rejected for dev; recommended for production.
- **Customer-managed KMS key:** rejected for cost; recommended for production.
