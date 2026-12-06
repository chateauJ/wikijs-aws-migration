# ADR-002: Cutover mechanism

**Status:** Accepted · **Date:** 2026-12-05 · **Decider:** Jason Chau · **Related:** [ADR-001](001-target-architecture.md)

## Context
Cutover downtime must be under 5 minutes, the rollback must be rehearsed on video, and there was no pre-existing domain.

## Options considered
- ALB weighted target groups: the legacy host lives in another VPC (needs IP targets over peering) and hides the DNS cutover real customers use.
- Private hosted zone: can't be demoed publicly.
- **Route 53 weighted records on a registered domain (chosen).**

## Decision
`wiki.chaujason.dev` has two weighted records: `legacy` (A → legacy Elastic IP) and `aws` (alias → CloudFront). TTL is 60 s from day one. The hosted zone is imported into the persistent foundation stack.

**Traffic mode: A, hard flip.** Freeze writes → drain CDC → sync sequences → weights 100/0 → 0/100. Rollback = flip the weights back. Writes made after cutover are lost on rollback, and that loss is documented in the runbook.

Mode C (pre-armed reverse replication, RDS → legacy) is a stretch goal, attempted only if the full rehearsal goes well.

## Consequences
- Downtime is bounded by the 60 s TTL plus the write-freeze and CDC-drain steps; the real figure is `[MEASURE: actual downtime]` from the rehearsal.
- Rollback is a weight flip, but data written to the target after cutover does not return to legacy (mode A).
- The domain must be registered and its hosted zone imported before the first legacy deploy, because the certificates are issued against it.
- Confirmed 2026-12-06 (Jason): no further consequences beyond those above.
