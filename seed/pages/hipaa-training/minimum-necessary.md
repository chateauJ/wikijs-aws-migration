---
title: Minimum Necessary Standard
path: hipaa/training/minimum-necessary
description: Using, sharing and requesting only the minimum PHI needed to do the job.
tags: [hipaa, training, policy, privacy]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Minimum Necessary Standard

**Owner:** Privacy Officer · **Required for:** all workforce members

## The rule
Use, disclose and request only the **minimum** protected health information needed for the task. It does not apply to treatment: clinicians may see what they need to care for the patient.

## In practice
- **Role-based access.** Systems grant access by job role. A Billing Specialist sees billing data, not clinical notes.
- **Reports.** Remove columns the recipient does not need. Prefer counts to lists.
- **Email.** Send a link to the record in the secure application, not the data itself.
- **Test data.** Development and test environments use synthetic data only, never copies of production records.

## Examples
| Situation | Minimum necessary |
|---|---|
| Scheduling calls a patient to confirm a visit | Name, phone and appointment time, not the diagnosis |
| A vendor fixes a reporting bug | Synthetic or de-identified sample data |
| A manager reviews overtime | Staff hours, no patient data |

## Monitoring
Access logs are reviewed monthly. Unusual access (a colleague's chart, a public figure's chart) triggers a review by the Privacy Officer.
