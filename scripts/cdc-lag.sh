#!/usr/bin/env bash
# `make cdc-lag` (Issue #9 done-when, [MEASURE: CDC lag]): edit a page on legacy and time how
# long it takes to show up on RDS.
#   1. start the wikijs-migrate task with MODE=watch: it polls RDS every 100 ms for a marker
#   2. once it runs, append the marker (an HTML comment) to the content of legacy's
#      lowest-id page, through SSM; legacy's clock_timestamp() of the UPDATE is T0
#   3. the task reports RDS's clock_timestamp() when the marker first shows up: T1
# Lag = T1 - T0, both from database clocks (Amazon Time Sync on both). The edit goes in
# through SQL, as a stand-in for an editor's save: it changes the page's content column (a
# LOB) and updatedAt, not Wiki.js's render. With writes frozen on legacy, a marker that
# arrives also proves CDC has applied everything committed before it (DMS applies in commit
# order), which is the cutover's drain check (ADR-002); the edit gets through the freeze.
# BEFORE_EDIT=<command> runs once the watcher polls, right before the edit: `make cutover`
# freezes legacy there (scripts/legacy-freeze.sh), so the watcher's start (a Fargate launch)
# falls before the write freeze, not inside the write window.
# Optional: TF, AWS (binaries, for tests), REGION, DMS_DIR, LEGACY (stack dirs),
#   TIMEOUT (watch, s, default 180), WARMUP (s between task start and the edit, default 8),
#   BEFORE_EDIT.
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
DMS_DIR=${DMS_DIR:-infra/target/dms}
LEGACY=${LEGACY:-infra/legacy}
TIMEOUT=${TIMEOUT:-180}
WARMUP=${WARMUP:-8}
export TF AWS REGION LEGACY

here=$(dirname "$0")
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
say() { echo "cdc-lag: $*"; }

marker="cdc-probe-$(date -u +%Y%m%dT%H%M%SZ)-$RANDOM"
cluster=$(field "$("$TF" -chdir="$DMS_DIR" output -json migrate_task)" 'd["cluster"]')

task_arn=$("$here/run-task.sh" start "$DMS_DIR" migrate_task MODE=watch "MARKER=$marker" "WATCH_TIMEOUT_S=$TIMEOUT")
stop_watch() { "$AWS" ecs stop-task --region "$REGION" --cluster "$cluster" --task "$task_arn" >/dev/null 2>&1 || true; }
say "watcher ${task_arn##*/} started, waiting for it to run"
"$AWS" ecs wait tasks-running --region "$REGION" --cluster "$cluster" --tasks "$task_arn" || { stop_watch; exit 1; }
sleep "$WARMUP"
if [ -n "${BEFORE_EDIT:-}" ]; then
  "$BEFORE_EDIT" || { stop_watch; echo "cdc-lag: BEFORE_EDIT ($BEFORE_EDIT) failed" >&2; exit 1; }
fi

edit=$(mktemp "${TMPDIR:-/tmp}/cdc-lag.XXXXXX")
trap 'rm -f "$edit"' EXIT
# The SET lets the marker through the cutover's write freeze (legacy-freeze.sql), which only
# changes the database's default; it changes nothing when legacy isn't frozen.
cat > "$edit" <<SQL
SET default_transaction_read_only = off;
UPDATE pages
SET content = regexp_replace(coalesce(content, ''), E'\\n<!-- cdc-probe-[^>]* -->\$', '') || E'\\n<!-- $marker -->',
    "updatedAt" = to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
WHERE id = (SELECT min(id) FROM pages)
RETURNING id, to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
SQL
returned=$("$here/legacy-sql.sh" "$edit") || { stop_watch; exit 1; }
edited=$(grep -m1 '|' <<<"$returned" || true) # "id|T0", or nothing when legacy has no page
if [ -z "$edited" ]; then
  stop_watch
  echo "cdc-lag: legacy has no pages to edit; finish its setup and add some first (#4 seeds them)" >&2
  exit 1
fi
page=${edited%%|*} t0=${edited#*|}
say "page $page edited on legacy at $t0 (T0)"

out=$("$here/run-task.sh" finish "$DMS_DIR" migrate_task "$task_arn")
seen=$(grep '^{"mode": *"watch"' <<<"$out" | tail -1) || { echo "$out" >&2; exit 1; }
first=$(field "$seen" 'd["first_poll_at"]') t1=$(field "$seen" 'd["seen_at"]')
lag=$(elapsed "$t0" "$t1")
say "page $page on RDS at $t1 (T1), after $(field "$seen" 'd["polls"]') polls"
case "$(elapsed "$first" "$t0")" in # negative: the watcher started polling after the edit
  -*) say "warning: the watcher's first poll ($first) came after the edit, so ${lag}s is an upper bound; raise WARMUP" ;;
esac
say "CDC lag: ${lag}s"
