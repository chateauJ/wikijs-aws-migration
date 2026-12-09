#!/usr/bin/env bash
# `make migrate-start` (Issue #9): a fresh DMS full load from legacy into RDS, then CDC.
#   1. park Wiki.js on the target (autoscaling min 0, desired 0): nothing else may write to
#      RDS while DMS loads it. Wiki.js already created its tables there at its first boot.
#   2. stop the DMS task if it's running: every start is a fresh full load
#   3. wikijs-migrate MODE=prepare: DMS login, control schema, nullable LOB columns, and
#      every Wiki.js table emptied in one statement (scripts/migrate-prepare.sql)
#   4. test both endpoints from the replication instance (legacy over peering, RDS over TLS)
#   5. start the task: start-replication the first time, reload-target after that
#   6. wait until the full load is done and CDC is running; print how long the load took.
#      Judged from the table statistics: after a reload-target DMS can leave the task's own
#      statistics at the previous load's 100% and times (seen live, #9).
# Wiki.js stays parked: `make migrate-stop` finishes RDS and starts it again.
# Optional: TF, AWS (binaries, for tests), REGION, DMS_DIR, COMPUTE (stack dirs),
#   TIMEOUT (full-load wait, s, default 1800), INTERVAL (poll, s, default 15).
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
DMS_DIR=${DMS_DIR:-infra/target/dms}
COMPUTE=${COMPUTE:-infra/target/compute}
TIMEOUT=${TIMEOUT:-1800}
INTERVAL=${INTERVAL:-15}
export TF AWS REGION

here=$(dirname "$0")
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
say() { echo "migrate-start: $*"; }
die() { echo "migrate-start: $*" >&2; exit 1; }

task=$("$TF" -chdir="$DMS_DIR" output -raw replication_task_arn 2>/dev/null) ||
  die "the dms layer is not up; run 'make legacy-up target-up' (it needs legacy for the source endpoint)"
instance=$("$TF" -chdir="$DMS_DIR" output -raw replication_instance_arn)
endpoints=$("$TF" -chdir="$DMS_DIR" output -json endpoint_arns)
service=$("$TF" -chdir="$COMPUTE" output -json service)
cluster=$(field "$service" 'd["cluster"]')
svc=$(field "$service" 'd["service"]')

task_json() {
  "$AWS" dms describe-replication-tasks --region "$REGION" \
    --filters "Name=replication-task-arn,Values=$task" --query 'ReplicationTasks[0]' --output json
}

# 1. Park Wiki.js.
say "parking Wiki.js ($cluster/$svc: autoscaling min 0, desired 0)"
"$AWS" application-autoscaling register-scalable-target --region "$REGION" --service-namespace ecs \
  --resource-id "service/$cluster/$svc" --scalable-dimension ecs:service:DesiredCount --min-capacity 0
"$AWS" ecs update-service --region "$REGION" --cluster "$cluster" --service "$svc" --desired-count 0 \
  --query 'service.desiredCount' --output text >/dev/null
"$AWS" ecs wait services-stable --region "$REGION" --cluster "$cluster" --services "$svc"

# 2. A running task would load into tables that prepare is about to empty.
j=$(task_json)
status=$(field "$j" 'd["Status"]')
previous_start=$(field "$j" 'd.get("ReplicationTaskStartDate")') # step 6 waits for a new one
case "$status" in
  running|starting|resuming)
    say "stopping the running task first (status $status)"
    "$AWS" dms stop-replication-task --region "$REGION" --replication-task-arn "$task" >/dev/null
    "$AWS" dms wait replication-task-stopped --region "$REGION" --filters "Name=replication-task-arn,Values=$task"
    status=stopped ;;
  ready|stopped|failed) ;;
  *) die "the task is '$status'; wait for it to settle and run this again" ;;
esac

# 3. Prepare RDS.
say "preparing RDS (wikijs-migrate MODE=prepare)"
"$here/run-task.sh" run "$DMS_DIR" migrate_task MODE=prepare

# 4. Endpoint connections (the target's dms login exists only after step 3).
for ep in source target; do
  arn=$(field "$endpoints" "d[\"$ep\"]")
  "$AWS" dms test-connection --region "$REGION" --replication-instance-arn "$instance" --endpoint-arn "$arn" >/dev/null
  deadline=$((SECONDS + 300))
  while :; do
    conn=$("$AWS" dms describe-connections --region "$REGION" \
      --filters "Name=endpoint-arn,Values=$arn" "Name=replication-instance-arn,Values=$instance" \
      --query 'Connections[0]' --output json)
    case "$(field "$conn" 'd["Status"]')" in
      successful) say "$ep endpoint: connection ok"; break ;;
      failed) die "$ep endpoint: connection failed: $(field "$conn" 'd.get("LastFailureMessage")')" ;;
    esac
    [ "$SECONDS" -lt "$deadline" ] || die "$ep endpoint: connection test still running after 300s"
    sleep "$INTERVAL"
  done
done

# 5. Start.
start_type="reload-target"
[ "$status" = ready ] && start_type="start-replication"
say "starting the task ($start_type)"
"$AWS" dms start-replication-task --region "$REGION" --replication-task-arn "$task" \
  --start-replication-task-type "$start_type" >/dev/null

# 6. Wait for the full load: every table completed by a load that began after this start.
# load_state <table statistics json> <task start>: "<tables> <loaded since the start>
# <errored tables or -> <first table load start or -> <last table load end or ->".
load_state() {
  python3 -c '
import json, sys
from datetime import datetime
tables, start = json.loads(sys.argv[1]), datetime.fromisoformat(sys.argv[2])
fresh = [t for t in tables if t.get("TableState") == "Table completed" and t.get("FullLoadEndTime")
         and datetime.fromisoformat(t.get("FullLoadStartTime") or "0001-01-01T00:00:00+00:00") >= start]
errored = [t["TableName"] for t in tables if t.get("TableState") == "Table error"]
first = min((t["FullLoadStartTime"] for t in fresh), key=datetime.fromisoformat, default="-")
last = max((t["FullLoadEndTime"] for t in fresh), key=datetime.fromisoformat, default="-")
print(len(tables), len(fresh), ",".join(errored) or "-", first, last)
' "$1" "$2"
}

waited=$SECONDS
while :; do
  j=$(task_json)
  st=$(field "$j" 'd["Status"]')
  case "$st" in
    failed|stopped)
      die "the task $st: $(field "$j" 'd.get("StopReason") or ""') $(field "$j" 'd.get("LastFailureMessage") or ""')
see CloudWatch Logs group $("$TF" -chdir="$DMS_DIR" output -raw task_log_group)" ;;
  esac
  start=$(field "$j" 'd.get("ReplicationTaskStartDate")')
  if [ -z "$start" ] || [ "$start" = "$previous_start" ]; then
    say "$st: waiting for DMS to record this start"
  else
    stats=$("$AWS" dms describe-table-statistics --region "$REGION" --replication-task-arn "$task" \
      --query 'TableStatistics' --output json)
    read -r total loaded errored first last <<<"$(load_state "$stats" "$start")"
    [ "$errored" = - ] || die "table(s) errored: $errored; see 'make migrate-status'"
    [ "$st" = running ] && [ "$total" -gt 0 ] && [ "$loaded" = "$total" ] && break
    say "$st: full load, $loaded of $total tables loaded"
  fi
  [ $((SECONDS - waited)) -lt "$TIMEOUT" ] || die "full load not done after ${TIMEOUT}s"
  sleep "$INTERVAL"
done

load_s=$(elapsed "$first" "$last")
say "full load done: $total tables in ${load_s}s (first table's load start to last table's end); CDC is running"
say "next: make verify-data (counts), make cdc-lag (CDC lag), make migrate-status"
