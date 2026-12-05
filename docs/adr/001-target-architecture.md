# ADR-001: Target architecture for the Wiki.js migration

**Status:** Proposed · **Date:** 2026-12-05 · **Decider:** Jason Chau · **Related:** 7R assessment

## Context
TechHealth's knowledge base (see `docs/assessment/7r.md`) is being replatformed from a single EC2 host to managed AWS services. Requirements: IaC, auditability, network security, reproducible environments, under 5 minutes of cutover downtime, and a low budget with nightly teardown. No PHI is stored, but the design follows HIPAA-eligible patterns.

## Decision
**Region:** us-west-2 (Oregon) · **AZs:** 2 · **IaC:** Terraform

| Layer | Choice |
|---|---|
| Network | New VPC; public subnets (ALB only) and private subnets (Fargate, RDS, DMS) in 2 AZs; **no NAT Gateway** |
| Private egress | VPC endpoints: interface endpoints for `ecr.api`, `ecr.dkr`, `logs` and `secretsmanager`; a gateway endpoint for S3 (free) |
| Legacy link | Legacy VPC ↔ new VPC peering (stands in for a site-to-site VPN or Direct Connect) |
| Compute | ECS Fargate service running Wiki.js (pinned image tag in ECR); Service Auto Scaling, target tracking on CPU, min 1 / max 3 |
| Load balancing | Internet-facing ALB, HTTPS between CloudFront and the ALB |
| Data | RDS PostgreSQL, **Single-AZ** `db.t4g.micro`, encrypted with KMS, automated backups |
| Migration | DMS replication instance (smallest size), full load + CDC from legacy Postgres |
| Edge | CloudFront (default `*.cloudfront.net` domain) + AWS WAF managed rule groups |
| Secrets | Secrets Manager for DB credentials, injected into the task definition |
| Access | SSM Session Manager only; no SSH keys, no port 22 |
| Audit/Ops | CloudTrail (management events), CloudWatch logs, alarms and dashboard, AWS Backup plan for RDS |
| Tagging | `project=wikijs-aws-migration`, `env`, `owner` on every resource |

**Security groups (chain):** CloudFront prefix list → ALB:443 → Fargate:3000 → RDS:5432. DMS → RDS:5432 and → legacy:5432 over peering. Nothing else is open.

**Cutover mechanism:** *pending ADR-002* (no custom domain; see options there).

```mermaid
flowchart LR
  U[Staff] --> CF[CloudFront + WAF] --> ALB
  subgraph New VPC
    ALB --> ECS[Fargate: Wiki.js]
    ECS --> RDS[(RDS Postgres)]
    ECS -.-> VPCE[VPC endpoints]
    DMS[DMS] --> RDS
  end
  subgraph Legacy VPC
    EC2[EC2: docker-compose Wiki.js + Postgres]
  end
  EC2 -- peering --> DMS
```

## Lifecycle: nightly teardown
Two Terraform root modules:
- `foundation/` (persistent, about $1–2/month): state bucket, ECR repository, CloudTrail and its log bucket, latest RDS snapshot. *[DECISION: whether the KMS key lives here; see Consequences]*
- `env/` (destroyed nightly): VPCs, endpoints, ALB, ECS, RDS (restored from snapshot), DMS, CloudFront, WAF, legacy EC2.

## Consequences
- ✅ No public compute or DB; every API call is audited; full rebuild from code.
- ✅ Host and DB patching move to AWS (shared responsibility model; see the assessment).
- ⚠️ **Single-AZ RDS:** an AZ outage takes the DB down (RTO equals the snapshot restore time). For production, **Multi-AZ** is recommended (it roughly doubles DB cost). That's a deliberate trade-off for a dev/demo environment.
- ⚠️ **Gotchas of nightly teardown:** Secrets Manager needs `recovery_window_in_days = 0`, or the name collides on rebuild. KMS keys can't be deleted immediately (a 7-day minimum wait), so keep one key in `foundation/` or use AWS-managed keys. RDS final snapshots need unique names.
- ⚠️ Wiki.js must run without internet egress (spike in Issue 1).

## Estimated cost (approximate; verify in the AWS Pricing Calculator)
| Item | ≈ $/hour while up |
|---|---|
| 4 interface endpoints × 2 AZs | 0.08 |
| ALB (+ public IPv4) | 0.03 |
| Fargate (1–2 small tasks) | 0.03–0.05 |
| RDS db.t4g.micro | 0.02 |
| DMS (smallest instance) | 0.02 |
| Legacy EC2 t3.small (+ public IPv4) | 0.03 |
| WAF (prorated ACL + rules) | 0.01 |
| **Total** | **≈ 0.22–0.25** |

At ~6 hours a day for 6 days, that's **≈ $8–9 for W1**, and endpoints come to **≈ $3**, under the $5 cap. Running 24/7, it would be about $170/month, which is why nightly teardown is mandatory.

## Alternatives considered
- **Public subnets + public IPs for Fargate:** about $0.08/hr cheaper, but compute would be reachable from the internet. Rejected for a healthcare customer.
- **NAT Gateway:** about $0.045/hr plus data charges, and it allows open-ended egress. Rejected on cost and on the principle of least egress.
- **Multi-AZ RDS:** rejected for dev; recommended for production.
