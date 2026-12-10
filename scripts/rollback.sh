#!/usr/bin/env bash
# `make rollback` (#10, ADR-002 mode A): back to legacy, from any point of a cutover.
#   1. flip      weights legacy 100 / aws 0 in one Route 53 change batch (nothing to do if
#                they already are), waited to INSYNC
#   2. unfreeze  legacy's `wiki` database read-write again (scripts/legacy-unfreeze.sql)
#   3. log the data-loss window: the target took writes from the cutover's flip until its last
#      client moved back, up to one TTL after this flip is INSYNC. Those writes aren't on
#      legacy (mode A: no reverse replication).
# Flip first, then unfreeze: legacy takes writes again only once DNS sends clients to it, so the
# two sides never both take writes from new lookups. Stamps each step into $RESULTS/timeline.log.
# Optional: TF, AWS (binaries, for tests), REGION, EDGE, LEGACY (stack dirs), RESULTS
#   (directory, default loadtest/results), TTL (s, 60, the records' TTL), and for tests the
#   steps' commands: LEGACY_SQL, DNS_WEIGHTS.
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
EDGE=${EDGE:-infra/target/edge}
LEGACY=${LEGACY:-infra/legacy}
RESULTS=${RESULTS:-loadtest/results}
TTL=${TTL:-60}
export TF AWS REGION EDGE LEGACY

here=$(dirname "$0")
LEGACY_SQL=${LEGACY_SQL:-$here/legacy-sql.sh}
DNS_WEIGHTS=${DNS_WEIGHTS:-$here/dns-weights.sh}

# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
say() { echo "rollback: $*"; }
mkdir -p "$RESULTS"
timeline="$RESULTS/timeline.log"
mark() { say "$(stamp "$timeline" "$@")"; }

mark rollback_requested
"$DNS_WEIGHTS" set 100 0
mark rollback_insync
out=$("$LEGACY_SQL" "$here/legacy-unfreeze.sql")
mark unfrozen "$(grep -m1 '^sessions_ended=' <<<"$out" || echo 'sessions_ended=?')"

# The data-loss window: from the last cutover flip before this rollback to this flip's INSYNC
# plus one TTL.
window=$(python3 - "$timeline" "$TTL" <<'PY'
import sys
from datetime import datetime, timedelta
ev = [l.split()[:2] for l in open(sys.argv[1]) if len(l.split()) >= 2]
t = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
insync = [a for a, b in ev if b == "rollback_insync"][-1]
requested = [a for a, b in ev if b == "rollback_requested"][-1]
flips = [a for a, b in ev if b == "flip_requested" and t(a) < t(requested)]
# A flip from an earlier cutover that an earlier rollback already undid doesn't count.
earlier = [a for a, b in ev if b == "rollback_requested" and t(a) < t(requested)]
if flips and (not earlier or t(flips[-1]) > t(earlier[-1])):
    end = t(insync) + timedelta(seconds=float(sys.argv[2]))
    z = lambda d: d.isoformat(timespec="milliseconds").replace("+00:00", "Z")
    print(f"{flips[-1]} {z(end)} {(end - t(flips[-1])).total_seconds():.1f}s")
PY
)
if [ -n "$window" ]; then
  mark loss_window "$window"
  read -r from to secs <<<"$window"
  say "data-loss window: writes made on the target from $from to $to ($secs) are not on legacy (ADR-002 mode A)."
else
  say "no cutover flip since the last rollback in $timeline: public DNS never sent clients to the target, so no writes are lost."
fi
say "legacy is live and writable. Before another cutover: 'make migrate-status'; if the DMS task is stopped, 'make migrate-start'."
