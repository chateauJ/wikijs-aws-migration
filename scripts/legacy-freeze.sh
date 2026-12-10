#!/usr/bin/env bash
# The cutover's write freeze on legacy (#10, ADR-002): runs scripts/legacy-freeze.sql through
# SSM (legacy-sql.sh). With TIMELINE set, stamps freeze_requested before and frozen after
# (with the number of Wiki.js sessions ended) into it. `make cutover` runs it as cdc-lag.sh's
# BEFORE_EDIT, so the drain watcher is already polling RDS when writes stop.
# Optional: TF, AWS, REGION, LEGACY (passed on to legacy-sql.sh), TIMELINE, and for tests
#   LEGACY_SQL (the command).
set -euo pipefail

here=$(dirname "$0")
LEGACY_SQL=${LEGACY_SQL:-$here/legacy-sql.sh}
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
mark() { if [ -n "${TIMELINE:-}" ]; then echo "legacy-freeze: $(stamp "$TIMELINE" "$@")"; else echo "legacy-freeze: $*"; fi; }

mark freeze_requested
out=$("$LEGACY_SQL" "$here/legacy-freeze.sql")
mark frozen "$(grep -m1 '^sessions_ended=' <<<"$out" || echo 'sessions_ended=?')"
