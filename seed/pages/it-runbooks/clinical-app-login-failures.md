---
title: Clinical App Login Failures
path: it-ops/runbooks/clinical-app-login-failures
description: Triage for staff who cannot sign in to the clinical records application.
tags: [it, runbook, identity]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Clinical App Login Failures

**Owner:** IT Service Desk Lead · **Severity guide:** one user = SEV4, one unit = SEV3, site-wide = SEV1 (see [Incident Severity Levels](/on-call/incident-severity))

## 1. Scope it
- One user, one unit, or everyone? Ask the Charge Nurse on a second unit to try.
- Check the status page and the #it-incidents channel for an open incident.

## 2. One user
1. Confirm the account is not locked: identity console → user → *Sign-in status*.
2. If locked after failed attempts, unlock it and walk the user through a password reset ([Password Reset and MFA Re-enrollment](/it-ops/runbooks/password-reset-mfa)).
3. If the MFA prompt never arrives, check the device time is correct and re-enroll the authenticator.

## 3. Many users
1. Check the identity provider health dashboard and the federation certificate expiry.
2. Check the application's login service logs for `SAML assertion expired` or clock skew.
3. If the identity provider is down, start the **downtime procedure**: units switch to read-only printouts and paper orders. The Clinical Operations Manager announces it.

## Escalation
Page the On-call SRE if more than one unit is affected for 10 minutes.

## Afterwards
Write the timeline in the incident ticket. Site-wide outages get a [post-incident review](/on-call/post-incident-review).
