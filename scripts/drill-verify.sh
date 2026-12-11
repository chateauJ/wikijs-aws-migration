#!/usr/bin/env bash
# `make drill-verify` (#22, ADR-001 Amendment 2 step 7): after `make restore-drill`, checks on the
# target (scripts/drill-wiki.sh verify, through CloudFront) that every seed page is there once and
# canary-after-backup is not, then writes $DRILL_JSON (docs/results/restore-drill-<date>.json)
# from that and the drill's $DRILL_LOG:
#   recovery point ARN and creation time; canary path and when it was saved; T0, T1, T2;
#   db_recovery_s = T1 - T0; service_recovery_s = T2 - T0; recovery_point_s = T0 - recovery
#   point creation (the data-loss window the missing canary proves); seed page and canary results
# Exits 1 (the JSON is still written, with "pass": false) unless every seed page is present and
# the canary is absent. T0-T2 and the canary time come from this machine's clock (lib.sh `now`);
# the recovery point's creation time comes from AWS Backup.
# Needs: DRILL_LOG, DRILL_JSON, SITE_HOST. Optional: DRILL_WIKI (command, for tests), plus what
#   drill-wiki.sh reads.
set -euo pipefail

: "${DRILL_LOG:?set DRILL_LOG}" "${DRILL_JSON:?set DRILL_JSON}" "${SITE_HOST:?set SITE_HOST}"
here=$(dirname "$0")
DRILL_WIKI=${DRILL_WIKI:-$here/drill-wiki.sh}
[ -s "$DRILL_LOG" ] || { echo "drill-verify: no drill log at $DRILL_LOG" >&2; exit 1; }

check=$("$DRILL_WIKI" verify)
mkdir -p "$(dirname "$DRILL_JSON")"
python3 - "$DRILL_LOG" "$check" "$DRILL_JSON" <<'PY'
import json, sys
from datetime import datetime

log, check, out = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3]
events = []
for line in open(log, encoding="utf-8"):
    f = line.split()
    if len(f) >= 2:
        events.append(f)

def last(name, after=-1, where=lambda f: True):
    found = None
    for i, f in enumerate(events):
        if i > after and f[1] == name and where(f):
            found = (i, f)
    return found

def die(msg):
    print(f"drill-verify: {msg}", file=sys.stderr)
    sys.exit(1)

t0 = last("restore_t0") or die("no restore_t0 in the log: run make restore-drill first")
arn = t0[1][2]
backup = last("backup_completed", where=lambda f: f[2] == arn)
if not backup or backup[0] > t0[0]:
    die(f"no backup_completed for {arn} before the restore")
canary = last("canary_saved", after=backup[0])
if not canary or canary[0] > t0[0]:
    die("no canary_saved between the backup and the restore")
t1 = last("restore_t1", after=t0[0]) or die("no restore_t1 after restore_t0: the restore did not finish")
t2 = last("restore_t2", after=t0[0]) or die("no restore_t2 after restore_t0: Wiki.js was not back")

ts = lambda s: datetime.fromisoformat(s)
secs = lambda a, b: round((ts(b) - ts(a)).total_seconds(), 2)
created = backup[1][3]
seed_ok = not check["missing"] and not check["duplicated"]
result = {
    "drill": "restore-drill",
    "issue": 22,
    "adr": "docs/adr/001-amendment-2-restore-drill.md",
    "recovery_point": {"arn": arn, "created": created},
    "canary": {"path": canary[1][2], "marker": canary[1][3], "saved": canary[1][0],
               "absent_after_restore": check["canary_absent"]},
    "t0_restore_started": t0[1][0],
    "t1_db_available": t1[1][0],
    "t2_service_recovered": t2[1][0],
    "db_recovery_s": secs(t0[1][0], t1[1][0]),
    "service_recovery_s": secs(t0[1][0], t2[1][0]),
    "recovery_point_s": secs(created, t0[1][0]),
    "seed_pages": {"expected": check["seed_pages"], "missing": check["missing"],
                   "duplicated": check["duplicated"], "all_present": seed_ok},
    "pages_after_restore": check["pages"],
    "checked_via": check["backend"],
    "pass": seed_ok and check["canary_absent"],
}
with open(out, "w", encoding="utf-8") as fh:
    json.dump(result, fh, indent=2)
    fh.write("\n")
print(f"drill-verify: wrote {out}")
print(f"drill-verify: seed pages: {check['seed_pages'] - len(check['missing'])} of {check['seed_pages']} present"
      + (f"; missing {check['missing']}" if check["missing"] else "")
      + (f"; duplicated {check['duplicated']}" if check["duplicated"] else ""))
print(f"drill-verify: {result['canary']['path']}: " + ("absent (lost with the incident, as it should be)" if check["canary_absent"] else "STILL THERE: the DB was not restored from the backup"))
print(f"drill-verify: database recovery {result['db_recovery_s']} s, service recovery {result['service_recovery_s']} s, "
      f"recovery point {result['recovery_point_s']} s")
print("drill-verify: " + ("PASS" if result["pass"] else "FAIL"))
sys.exit(0 if result["pass"] else 1)
PY
