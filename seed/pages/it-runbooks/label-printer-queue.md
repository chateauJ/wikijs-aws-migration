---
title: Clinical Label Printer Queue Stuck
path: it-ops/runbooks/label-printer-queue
description: Clearing a stuck specimen or wristband label printer queue on a clinical unit.
tags: [it, runbook, printing]
---
> **SYNTHETIC — TechHealth Inc. (fictional).** Demo content for a migration exercise. No real people, patients or PHI.

# Clinical Label Printer Queue Stuck

**Owner:** IT Service Desk Lead · **Severity:** SEV3 (labels block specimen collection; the unit can use a neighbouring printer meanwhile)

## Quick fixes, in order
1. Check the printer: labels loaded, ribbon present, no red light. Close the lid firmly.
2. Power-cycle the printer and wait one minute.
3. Print a test label from the printer's own button.

## Clear the queue
1. Print server → the unit's queue → cancel jobs older than 10 minutes.
2. Restart the print spooler service on the print server if the queue will not clear.
3. Ask the unit to reprint the last labels. Labels must be reprinted from the application, never photocopied.

## Still failing
- Swap in a spare printer from the unit's IT cabinet. The spare uses the same queue name.
- Raise a ticket with the hardware vendor through the Service Desk Lead.

## Patient safety note
While labels are unavailable, specimens wait at the bedside with the patient. Never move unlabeled specimens (see [Patient Identification](/clinical/sops/patient-identification)).
