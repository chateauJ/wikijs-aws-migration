---
title: TLS Certificate Renewal
path: it-ops/runbooks/certificate-renewal
description: Handling certificate expiry alerts for internal and public services.
tags: [it, runbook, tls]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# TLS Certificate Renewal

**Owner:** Platform Team · **Alert:** certificate expires in 21 days (warning) or 7 days (critical)

## Automatic renewal
Most services renew on their own through ACME. An alert means automatic renewal has failed at least twice.

## Triage
1. Find the certificate: the alert names the host and the issuer.
2. Check the renewal logs on the service for the last attempt and its error.
3. Common causes:
   - DNS validation record not created (permissions of the automation role changed).
   - HTTP validation blocked by a firewall rule or a maintenance page.
   - Rate limit reached after repeated rebuilds. Use the staging CA for test environments.

## Manual renewal
1. Fix the cause above, then trigger renewal from the service's admin command.
2. Confirm the new expiry date from outside the network: `openssl s_client -connect <host>:443 -servername <host>` and read `notAfter`.
3. Close the alert and note the cause in the ticket.

## Never
- Never disable certificate verification in a client to "get it working".
- Never commit private keys to version control.
