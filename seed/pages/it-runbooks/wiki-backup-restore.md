---
title: Wiki Backup and Restore
path: it-ops/runbooks/wiki-backup-restore
description: How the knowledge base is backed up, and the steps to restore it into a new database.
tags: [it, runbook, backup]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Wiki Backup and Restore

**Owner:** Platform Team · **RPO target:** 24 hours · **RTO target:** 2 hours

## What is backed up
| Item | How | Kept |
|---|---|---|
| Wiki database (pages, users, settings, assets) | Nightly logical dump | 14 days |
| Uploaded files | Stored in the database with the pages | with the database |
| Configuration | In version control | forever |

## Restore drill (quarterly)
1. Restore last night's dump into a new, empty database.
2. Start a wiki instance pointed at it, with no public traffic.
3. Check: the home page loads, a known page shows its latest edit, an uploaded image renders, and an admin can sign in.
4. Record the time from start to a working instance. That is the measured RTO.

## Real restore
1. Declare an incident ([Incident Severity Levels](/on-call/incident-severity)) and freeze edits: put the site in maintenance mode.
2. Restore the most recent good dump into a new database. Do not overwrite the damaged one: keep it for analysis.
3. Point the wiki at the new database and restart it.
4. Run the drill checks above, then lift the maintenance mode.
5. Tell users the restore point, so they can redo edits made after it.

## Related
- [Database Connection Exhaustion](/it-ops/runbooks/database-connection-exhaustion)
