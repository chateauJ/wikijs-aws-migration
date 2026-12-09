#!/usr/bin/env bash
# `make migrate-stop` (Issue #9): end the migration and hand RDS to Wiki.js.
#   1. stop the DMS task (CDC ends here: stop writes on legacy and let CDC catch up first;
#      `make cdc-lag` doubles as that check, ADR-002: freeze, drain, sync sequences, flip)
#   2. wikijs-migrate MODE=finalize: NOT NULL constraints back, sequences past the copied
#      ids, Wiki.js offline mode, the DMS login closed (migrate-finalize.sql, sync-sequences.sql)
#   3. start Wiki.js again at the compute layer's min_tasks and wait until it's stable
# Public DNS is untouched: the `aws` record keeps weight 0 until the cutover (#10).
# Optional: TF, AWS (binaries, for tests), REGION, DMS_DIR, COMPUTE (stack dirs).
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
DMS_DIR=${DMS_DIR:-infra/target/dms}
COMPUTE=${COMPUTE:-infra/target/compute}
export TF AWS REGION

here=$(dirname "$0")
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
say() { echo "migrate-stop: $*"; }

task=$("$TF" -chdir="$DMS_DIR" output -raw replication_task_arn 2>/dev/null) ||
  { echo "migrate-stop: the dms layer is not up" >&2; exit 1; }
service=$("$TF" -chdir="$COMPUTE" output -json service)
cluster=$(field "$service" 'd["cluster"]')
svc=$(field "$service" 'd["service"]')
min_tasks=$("$TF" -chdir="$COMPUTE" output -raw min_tasks)

# 1. Stop CDC.
status=$("$AWS" dms describe-replication-tasks --region "$REGION" \
  --filters "Name=replication-task-arn,Values=$task" --query 'ReplicationTasks[0].Status' --output text)
case "$status" in
  running|starting|resuming)
    say "stopping the task (status $status)"
    "$AWS" dms stop-replication-task --region "$REGION" --replication-task-arn "$task" >/dev/null
    "$AWS" dms wait replication-task-stopped --region "$REGION" --filters "Name=replication-task-arn,Values=$task" ;;
  *) say "task already $status" ;;
esac

# 2. Finish RDS.
say "finishing RDS (wikijs-migrate MODE=finalize)"
"$here/run-task.sh" run "$DMS_DIR" migrate_task MODE=finalize

# 3. Wiki.js back on.
say "starting Wiki.js ($cluster/$svc: autoscaling min $min_tasks, desired $min_tasks)"
"$AWS" application-autoscaling register-scalable-target --region "$REGION" --service-namespace ecs \
  --resource-id "service/$cluster/$svc" --scalable-dimension ecs:service:DesiredCount --min-capacity "$min_tasks"
"$AWS" ecs update-service --region "$REGION" --cluster "$cluster" --service "$svc" --desired-count "$min_tasks" \
  --query 'service.desiredCount' --output text >/dev/null
"$AWS" ecs wait services-stable --region "$REGION" --cluster "$cluster" --services "$svc"
say "done: RDS has legacy's data and Wiki.js runs on it; public DNS still answers legacy (cutover: #10)"
