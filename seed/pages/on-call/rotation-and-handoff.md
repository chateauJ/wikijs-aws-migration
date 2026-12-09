---
title: On-call Rotation and Handoff
path: on-call/rotation-and-handoff
description: How the platform on-call rotation works, and the weekly handoff.
tags: [on-call, process]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# On-call Rotation and Handoff

**Owner:** Engineering Manager

## Rotation
- One **primary** and one **secondary** On-call SRE, one week each, handing over Mondays at 10:00 local time.
- Primary acknowledges pages within 5 minutes; secondary is paged if the primary has not acknowledged within 10.
- Swaps are fine: update the schedule yourself and tell the team channel.

## Handoff checklist (Monday, 15 minutes)
- [ ] Open incidents and their owners.
- [ ] Alerts that fired more than twice: fix them or file a ticket to tune them.
- [ ] Planned changes this week (deploys, certificate renewals, database maintenance).
- [ ] Anything fragile: "if X pages, do Y first".

## Being on call
- Keep your laptop and phone charged and within reach. Respond from a place with a reliable connection.
- You are not expected to fix everything alone: escalate early ([Escalation Paths](/on-call/escalation-paths)).
- After a night with pages, take the morning off. Tell your manager; no approval needed.

## Related
- [Incident Severity Levels](/on-call/incident-severity)
