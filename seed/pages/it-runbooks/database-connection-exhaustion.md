---
title: Database Connection Exhaustion
path: it-ops/runbooks/database-connection-exhaustion
description: What to do when an application database runs out of connections.
tags: [it, runbook, database]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Database Connection Exhaustion

**Owner:** Platform Team · **Symptoms:** `too many connections` or `remaining connection slots are reserved` errors, health checks failing

## 1. Confirm
```sql
SELECT usename, application_name, state, count(*)
FROM pg_stat_activity
GROUP BY 1, 2, 3
ORDER BY 4 DESC;
```
Compare the total with the server's `max_connections`.

## 2. Find the source
- Many `idle in transaction` sessions: an application is holding transactions open. Find it by `application_name`.
- A sudden jump from one client: a deploy, a scaled-out service, or a runaway batch job.

## 3. Relieve
1. Scale the offending service down, or restart it to release its pool.
2. Only as a last resort, end idle sessions older than 10 minutes:
   ```sql
   SELECT pg_terminate_backend(pid) FROM pg_stat_activity
   WHERE state = 'idle in transaction' AND state_change < now() - interval '10 minutes';
   ```
3. Never terminate replication or migration sessions without asking the Database Owner.

## 4. Prevent
- Size each service's pool so the sum stays under 80% of `max_connections`.
- Add an alarm on connection count at 70%.

## Related
- [Wiki Backup and Restore](/it-ops/runbooks/wiki-backup-restore)
