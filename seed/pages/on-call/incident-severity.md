---
title: Incident Severity Levels
path: on-call/incident-severity
description: How to classify an incident, and what each severity level requires.
tags: [on-call, incident-response]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Incident Severity Levels

**Owner:** Engineering Manager · **Rule of thumb:** when unsure, pick the higher severity. Downgrading is cheap.

| Level | Meaning | Examples | Response |
|---|---|---|---|
| SEV1 | Patient care or the whole organization affected | Clinical app down site-wide, suspected data breach | Page primary and secondary, Incident Commander named, updates every 30 min |
| SEV2 | A major function degraded for many users | Wiki down, one hospital's printing down | Page primary, updates every hour |
| SEV3 | One unit or team affected, workaround exists | One unit's label printer | Business hours, ticket |
| SEV4 | One user, or cosmetic | One locked account | Service Desk queue |

## Incident Commander (SEV1 and SEV2)
The first responder is Incident Commander until they hand the role over. The Incident Commander coordinates and communicates; others fix.

## Communication
- SEV1: status page and an all-staff message from the Clinical Operations Manager.
- SEV2: status page and the affected teams' channels.

## Closing
An incident closes when the impact has ended, not when the root cause is found. SEV1 and SEV2 get a [Post-incident Review](/on-call/post-incident-review).
