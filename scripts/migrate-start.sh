#!/usr/bin/env bash
# `make migrate-start` (Issue #9): a fresh DMS full load from legacy into RDS, then CDC.
#   1. park Wiki.js on the target (autoscaling min 0, desired 0): nothing else may write to
#      RDS while DMS loads it. Wiki.js already created its tables there at its first boot.
#   2. stop the DMS task if it's running: every start is a fresh full load
#   3. wikijs-migrate MODE=prepare: DMS login, control schema, nullable LOB columns, and
#      every Wiki.js table emptied in one statement (scripts/migrate-prepare.sql)
#   4. test both endpoints from the replication instance (legacy over peering, RDS over TLS)
#   5. start the task: start-replication the first time, reload-target after that
#   6. wait until the full load is done and CDC is running; print how long the load took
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
status=$(field "$(task_json)" 'd["Status"]')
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
start_type=reload-target
[ "$status" = ready ] && start_type=start-replication
say "starting the task ($start_type)"
"$AWS" dms start-replication-task --region "$REGION" --replication-task-arn "$task" \
  --start-replication-task-type "$start_type" >/dev/null

# 6. Wait for the full load.
started=$SECONDS
while :; do
  j=$(task_json)
  st=$(field "$j" 'd["Status"]')
  stats=$(field "$j" 'json.dumps(d.get("ReplicationTaskStats") or {})')
  pct=$(field "$stats" 'd.get("FullLoadProgressPercent", 0)')
  loaded=$(field "$stats" 'd.get("TablesLoaded", 0)')
  loading=$(field "$stats" 'd.get("TablesLoading", 0)')
  queued=$(field "$stats" 'd.get("TablesQueued", 0)')
  errored=$(field "$stats" 'd.get("TablesErrored", 0)')
  case "$st" in
    failed|stopped)
      die "the task $st: $(field "$j" 'd.get("StopReason") or ""') $(field "$j" 'd.get("LastFailureMessage") or ""')
see CloudWatch Logs group $("$TF" -chdir="$DMS_DIR" output -raw task_log_group)" ;;
  esac
  [ "$errored" = 0 ] || die "$errored table(s) errored; see 'make migrate-status'"
  if [ "$st" = running ] && [ "$pct" = 100 ] && [ "$loaded" -gt 0 ] && [ "$loading" = 0 ] && [ "$queued" = 0 ]; then
    break
  fi
  say "$st: full load ${pct}% (tables loaded $loaded, loading $loading, queued $queued)"
  [ $((SECONDS - started)) -lt "$TIMEOUT" ] || die "full load not done after ${TIMEOUT}s"
  sleep "$INTERVAL"
done

load_s=$(elapsed "$(field "$stats" 'd.get("FullLoadStartDate")')" "$(field "$stats" 'd.get("FullLoadFinishDate")')")
say "full load done: $loaded tables in ${load_s:-?}s (DMS's own start/finish times); CDC is running"
say "next: make verify-data (counts), make cdc-lag (CDC lag), make migrate-status"
