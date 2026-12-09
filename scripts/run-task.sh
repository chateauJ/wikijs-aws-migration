#!/usr/bin/env bash
# Run a one-off Fargate task that a Terraform output describes, and fail unless it exits 0.
#   run-task.sh run    <stack dir> <output> [NAME=value ...]  start, wait, print its log
#   run-task.sh start  <stack dir> <output> [NAME=value ...]  start, print the task ARN
#   run-task.sh finish <stack dir> <output> <task ARN>        wait, print its log
# The output holds cluster, task_definition, container, subnets, security_groups, log_group
# and log_prefix: `db_bootstrap` in infra/target/data (#7), `migrate_task` in
# infra/target/dms (#9). NAME=value pairs become container environment overrides.
# The task runs in private subnets with no public IP. Messages are prefixed with the
# container name. Optional: TF, AWS (binaries, for tests), REGION (us-west-2).
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

usage() { echo "usage: $0 run|start <stack dir> <output> [NAME=value ...] | finish <stack dir> <output> <task ARN>" >&2; exit 2; }
[ $# -ge 3 ] || usage
action=$1 stack=$2 output=$3
shift 3

cfg=$("$TF" -chdir="$stack" output -json "$output")
cluster=$(field "$cfg" 'd["cluster"]')
container=$(field "$cfg" 'd["container"]')

start() {
  local task_def network overrides started task_arn
  task_def=$(field "$cfg" 'd["task_definition"]')
  network="awsvpcConfiguration={subnets=[$(field "$cfg" 'd["subnets"]')],securityGroups=[$(field "$cfg" 'd["security_groups"]')],assignPublicIp=DISABLED}"
  overrides=()
  if [ $# -gt 0 ]; then
    overrides=(--overrides "$(python3 -c '
import json, sys
env = [dict(zip(("name", "value"), a.split("=", 1))) for a in sys.argv[2:]]
print(json.dumps({"containerOverrides": [{"name": sys.argv[1], "environment": env}]}))' "$container" "$@")")
  fi
  started=$("$AWS" ecs run-task --region "$REGION" --cluster "$cluster" --task-definition "$task_def" \
    --launch-type FARGATE --count 1 --started-by "make-$container" \
    --network-configuration "$network" ${overrides[@]+"${overrides[@]}"} --output json)
  task_arn=$(field "$started" '(d.get("tasks") or [{}])[0].get("taskArn")')
  if [ -z "$task_arn" ]; then
    echo "$container: run-task failed: $(field "$started" 'json.dumps(d.get("failures"))' 2>/dev/null || echo "$started")" >&2
    return 1
  fi
  echo "$task_arn"
}

finish() {
  local task_arn=$1 described code reason
  "$AWS" ecs wait tasks-stopped --region "$REGION" --cluster "$cluster" --tasks "$task_arn"
  described=$("$AWS" ecs describe-tasks --region "$REGION" --cluster "$cluster" --tasks "$task_arn" --output json)
  code=$(field "$described" "[c for c in d[\"tasks\"][0][\"containers\"] if c[\"name\"] == \"$container\"][0].get(\"exitCode\")")
  reason=$(field "$described" 'd["tasks"][0].get("stoppedReason")')

  # The task prints one JSON line (no secrets) on success, or its error on failure.
  "$AWS" logs get-log-events --region "$REGION" --log-group-name "$(field "$cfg" 'd["log_group"]')" \
    --log-stream-name "$(field "$cfg" 'd["log_prefix"]')/$container/${task_arn##*/}" --start-from-head \
    --query 'events[].message' --output text 2>/dev/null | tr '\t' '\n' || true

  if [ "$code" = "0" ]; then
    echo "$container: ok"
  else
    echo "$container: FAILED (exit code: ${code:-none}; stopped reason: ${reason:-none})" >&2
    return 1
  fi
}

case "$action" in
  start) start "$@" ;;
  run)
    task_arn=$(start "$@")
    echo "$container: started ${task_arn##*/}, waiting for it to stop"
    finish "$task_arn" ;;
  finish) [ $# -eq 1 ] || usage; finish "$1" ;;
  *) usage ;;
esac
