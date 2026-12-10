---
title: Password Reset and MFA Re-enrollment
path: it-ops/runbooks/password-reset-mfa
description: Verifying identity before resetting a workforce password or re-enrolling multi-factor authentication.
tags: [it, runbook, identity]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Password Reset and MFA Re-enrollment

**Owner:** IT Service Desk Lead · **Applies to:** Service Desk Analysts

## Verify identity first
Social engineering targets the service desk. Before any reset:
1. Call the person back on the number in the HR directory, never on a number they give you.
2. Ask them to approve a push to their *current* registered device, if they still have it.
3. If they have no device, their manager must confirm their identity on a recorded call.

## Reset
1. Identity console → user → *Reset password*. Choose "must change at next sign-in".
2. Send the temporary password through the callback, never by email or chat.

## MFA re-enrollment
1. Remove the old authenticator only after identity is verified as above.
2. Have the user enroll the new device while you are on the call.
3. Ask them to sign in once to confirm.

## Red flags: stop and escalate to the Security Lead
- Urgency or pressure ("the CEO needs this now").
- Requests to reset an executive or an administrator account.
- More than one reset for the same account in 24 hours.

## Related
- [Security Awareness: Phishing and Devices](/hipaa/training/security-awareness)
