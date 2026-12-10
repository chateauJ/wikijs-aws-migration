#!/usr/bin/env bash
# `make cutover` (#10, ADR-002 mode A): move wiki.<domain> from legacy to the target.
#   gates   public DNS is legacy=100 aws=0; the DMS task runs (CDC) with every table Validated
#           and no failed records; `make verify-data`: legacy and RDS equal
#   freeze  legacy's `wiki` database turns read-only (scripts/legacy-freeze.sh). Reads keep
#           working; saves fail with an error; logins hang (Wiki.js writes lastLoginAt)
#   drain   `make cdc-lag`: its marker reaching RDS proves CDC has applied every earlier commit.
#           The freeze runs inside it, once its watcher polls RDS (BEFORE_EDIT)
#   finish  `make migrate-stop`: CDC stopped, RDS finalized (NOT NULL, sequences, offline mode,
#           dms login closed), Wiki.js running on RDS at min_tasks
#   check   every seed path answers 200 through CloudFront (site-check VIA=<distribution>),
#           before public DNS moves
#   flip    weights legacy 0 / aws 100 in one Route 53 change batch, waited to INSYNC
# Every step is stamped into $RESULTS/timeline.log (lib.sh `now`, this machine's clock, as the
# probe's): `make probe-summary` takes the write window from it, `make rollback` the data-loss
# window. FROM=<step> resumes at that step (the DNS gate always runs). A failure after the
# freeze prints where things stand and what to run next.
# Optional: TF, AWS (binaries, for tests), REGION, DMS_DIR, COMPUTE, EDGE, LEGACY (stack dirs),
#   RESULTS (directory, default loadtest/results), FROM (gates), TARGET_TIMEOUT (s, 300),
#   INTERVAL (s, 5), and for tests the steps' commands: VERIFY_DATA, LEGACY_SQL, CDC_LAG,
#   MIGRATE_STOP, SITE_CHECK, DNS_WEIGHTS, CURL.
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
DMS_DIR=${DMS_DIR:-infra/target/dms}
COMPUTE=${COMPUTE:-infra/target/compute}
EDGE=${EDGE:-infra/target/edge}
LEGACY=${LEGACY:-infra/legacy}
RESULTS=${RESULTS:-loadtest/results}
FROM=${FROM:-gates}
TARGET_TIMEOUT=${TARGET_TIMEOUT:-300}
INTERVAL=${INTERVAL:-5}
CURL=${CURL:-curl}
export TF AWS REGION DMS_DIR COMPUTE EDGE LEGACY

here=$(dirname "$0")
VERIFY_DATA=${VERIFY_DATA:-$here/verify-data.sh}
LEGACY_SQL=${LEGACY_SQL:-$here/legacy-sql.sh}
CDC_LAG=${CDC_LAG:-$here/cdc-lag.sh}
MIGRATE_STOP=${MIGRATE_STOP:-$here/migrate-stop.sh}
SITE_CHECK=${SITE_CHECK:-$here/site-check.sh}
DNS_WEIGHTS=${DNS_WEIGHTS:-$here/dns-weights.sh}

# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
say() { echo "cutover: $*"; }
mkdir -p "$RESULTS"
timeline="$RESULTS/timeline.log"
mark() { say "$(stamp "$timeline" "$@")"; }

steps=(gates freeze drain finish check flip)
case " ${steps[*]} " in *" $FROM "*) ;; *) echo "cutover: FROM must be one of: ${steps[*]}" >&2; exit 2 ;; esac
# run <step>: true when the step is at or after FROM.
run() { local s; for s in "${steps[@]}"; do [ "$s" = "$FROM" ] && return 0; [ "$s" = "$1" ] && return 1; done; }

stage=gates
on_exit() {
  local code=$?
  [ "$code" -eq 0 ] && return
  case "$stage" in
    gates) echo "cutover: stopped at the gates; nothing was changed" >&2 ;;
    freeze|drain)
      echo "cutover: stopped at '$stage'. Legacy may be read-only; CDC still runs; public DNS still answers legacy." >&2
      echo "cutover: fix it and run 'make cutover' again, or 'make rollback' to unfreeze legacy." >&2 ;;
    finish|check)
      echo "cutover: stopped at '$stage'. CDC is stopped or stopping, legacy is read-only, public DNS still answers legacy." >&2
      echo "cutover: fix the target and run 'make cutover FROM=check', or 'make rollback' to unfreeze legacy" >&2
      echo "cutover: (then 'make migrate-start' before another cutover)." >&2 ;;
    flip)
      echo "cutover: stopped during the flip; see '$DNS_WEIGHTS show'. 'make rollback' returns to legacy." >&2 ;;
  esac
  mark aborted "$stage" || true
}
trap on_exit EXIT

fqdn=$(field "$("$TF" -chdir="$EDGE" output -json aws_record)" 'd["fqdn"]')
fqdn=${fqdn%.}
cf=$("$TF" -chdir="$EDGE" output -raw distribution_domain_name)

# --- gates ------------------------------------------------------------------------------------
weights=$("$DNS_WEIGHTS" show)
[ "$weights" = "legacy=100 aws=0" ] ||
  { echo "cutover: public DNS is '$weights', not 'legacy=100 aws=0': already cut over, or mid-way?" >&2; exit 1; }
say "gate ok: DNS $weights"
mark cutover_start "from=$FROM"
if run gates; then
  task=$("$TF" -chdir="$DMS_DIR" output -raw replication_task_arn 2>/dev/null) ||
    { echo "cutover: the dms layer is not up" >&2; exit 1; }
  status=$("$AWS" dms describe-replication-tasks --region "$REGION" \
    --filters "Name=replication-task-arn,Values=$task" --query 'ReplicationTasks[0].Status' --output text)
  [ "$status" = running ] || { echo "cutover: the DMS task is '$status', not running (make migrate-start)" >&2; exit 1; }
  tables=$("$AWS" dms describe-table-statistics --region "$REGION" --replication-task-arn "$task" \
    --query 'TableStatistics' --output json)
  python3 - "$tables" <<'PY'
import json, sys
t = json.loads(sys.argv[1])
bad = [f"{x['TableName']} ({x.get('ValidationState', '-')})" for x in t if x.get("ValidationState") != "Validated"]
failed = sum(x.get("ValidationFailedRecords", 0) for x in t)
if not t or bad or failed:
    sys.exit(f"cutover: DMS validation not clean: {len(t) - len(bad)}/{len(t)} tables Validated, "
             f"{failed} failed records" + (f"; not Validated: {', '.join(bad)}" if bad else ""))
print(f"cutover: gate ok: DMS task running, {len(t)}/{len(t)} tables Validated, 0 failed records")
PY
  "$VERIFY_DATA"
  say "gate ok: verify-data"
  min_tasks=$("$TF" -chdir="$COMPUTE" output -raw min_tasks)
  [ "$min_tasks" -ge 2 ] || say "warning: min_tasks is $min_tasks; the rehearsal runs 2 (make target-up MIN_TASKS=2)"
fi

# --- freeze, drain, finish ----------------------------------------------------------------------
if run drain; then
  # The freeze runs inside cdc-lag, once its watcher polls RDS and right before its marker edit
  # (BEFORE_EDIT), so the watcher's Fargate launch isn't part of the write window.
  stage=drain
  hook=""
  if run freeze; then hook="$here/legacy-freeze.sh"; fi
  out=$(mktemp "${TMPDIR:-/tmp}/cutover-drain.XXXXXX")
  # pipefail: a marker that never reaches RDS, or a failed freeze, fails the cutover here.
  BEFORE_EDIT=$hook TIMELINE=$timeline LEGACY_SQL=$LEGACY_SQL "$CDC_LAG" | tee "$out"
  lag=$(grep -m1 'CDC lag:' "$out" || true)
  rm -f "$out"
  [ -n "$lag" ] || { echo "cutover: cdc-lag printed no lag" >&2; exit 1; }
  mark drained "${lag#cdc-lag: }"
fi
if run finish; then
  stage=finish
  "$MIGRATE_STOP"
  mark target_ready
fi

# --- check, flip --------------------------------------------------------------------------------
if run check; then
  stage=check
  start=$SECONDS
  until [ "$("$CURL" -s -o /dev/null -w '%{http_code}' --max-time 10 --connect-to "::$cf" "https://$fqdn/healthz" || true)" = 200 ]; do
    [ $((SECONDS - start)) -lt "$TARGET_TIMEOUT" ] ||
      { echo "cutover: https://$fqdn/healthz via $cf not 200 after ${TARGET_TIMEOUT}s" >&2; exit 1; }
    sleep "$INTERVAL"
  done
  EXPECT=cloudfront SITE_HOST=$fqdn VIA=$cf "$SITE_CHECK"
  mark target_checked
fi
stage=flip
mark flip_requested
"$DNS_WEIGHTS" set 0 100
mark flip_insync
stage=complete
mark cutover_done
say "public DNS now answers the target; clients move within the 60 s TTL."
say "next: watch the probe for CloudFront answers, then 'make site-check EXPECT=cloudfront' and"
say "'make loadtest LABEL=target'; 'make probe-summary' gives the write window."
