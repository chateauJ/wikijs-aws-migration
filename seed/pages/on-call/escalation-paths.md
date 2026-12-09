---
title: Escalation Paths
path: on-call/escalation-paths
description: Who to escalate to, for which kind of problem, and how.
tags: [on-call, escalation]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Escalation Paths

**Owner:** Engineering Manager

## Technical escalation
| Problem | First | Then |
|---|---|---|
| Platform, network, cloud | Primary On-call SRE | Secondary On-call SRE, then the Engineering Manager |
| Database | Primary On-call SRE | Database Owner |
| Identity and sign-in | IT Service Desk Lead | Identity Engineer on call |
| Clinical application behaviour | IT Service Desk Lead | Application vendor support, through the Service Desk Lead |

## Non-technical escalation
| Situation | Call |
|---|---|
| Suspected privacy or security breach | Security Lead and Privacy Officer, at any hour ([Reporting a Suspected Breach](/hipaa/training/breach-reporting)) |
| Patient care affected | Clinical Operations Manager |
| Media or public questions | Communications Lead; never answer yourself |

## How to escalate
1. Page through the paging system, not chat, so it is tracked.
2. Say what is broken, the impact, what you tried, and what you need.
3. Note the escalation and the time in the incident ticket.

Escalating is never a failure. Waiting too long is.
