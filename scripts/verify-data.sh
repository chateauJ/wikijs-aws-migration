#!/usr/bin/env bash
# `make verify-data` (Issue #9 done-when): rows and a checksum per Wiki.js table, legacy vs RDS.
# scripts/table-counts.sql runs on both sides: on legacy through SSM (scripts/legacy-sql.sh),
# on RDS through the wikijs-migrate task (MODE=counts). Prints one line per table and the
# page count, and fails on any difference. Exact only while nothing is writing to legacy
# that CDC hasn't applied yet (right after the full load, or after a write freeze).
# Optional: TF, AWS (binaries, for tests), REGION, DMS_DIR, LEGACY (stack dirs).
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
DMS_DIR=${DMS_DIR:-infra/target/dms}
LEGACY=${LEGACY:-infra/legacy}
export TF AWS REGION LEGACY

here=$(dirname "$0")

legacy=$("$here/legacy-sql.sh" "$here/table-counts.sql")
rds_log=$("$here/run-task.sh" run "$DMS_DIR" migrate_task MODE=counts)
rds=$(grep '^{"mode": *"counts"' <<<"$rds_log" | tail -1) ||
  { echo "verify-data: no counts in the task's output:" >&2; echo "$rds_log" >&2; exit 1; }

python3 - "$legacy" "$rds" <<'PY'
import json, sys
legacy = {t["table"]: t for t in json.loads(sys.argv[1])}
rds = {t["table"]: t for t in json.loads(sys.argv[2])["tables"]}
bad = []
print(f"{'table':<18} {'legacy':>8} {'rds':>8}  result")
for name in sorted(legacy.keys() | rds.keys()):
    a, b = legacy.get(name), rds.get(name)
    if a is None or b is None:
        verdict = "missing on " + ("legacy" if a is None else "RDS")
    elif a["rows"] != b["rows"]:
        verdict = "ROW COUNT DIFFERS"
    elif a["checksum"] != b["checksum"]:
        verdict = "CONTENT DIFFERS (same rows)"
    else:
        verdict = "ok"
    if verdict != "ok":
        bad.append(name)
    print(f"{name:<18} {a['rows'] if a else '-':>8} {b['rows'] if b else '-':>8}  {verdict}")
pages = (legacy.get("pages", {}).get("rows"), rds.get("pages", {}).get("rows"))
total = sum(t["rows"] for t in legacy.values())
print(f"pages: legacy {pages[0]}, RDS {pages[1]} | {len(legacy)} tables, {total} rows on legacy")
if bad:
    print("verify-data: MISMATCH in " + ", ".join(bad), file=sys.stderr)
    sys.exit(1)
print("verify-data: counts and checksums match")
PY
