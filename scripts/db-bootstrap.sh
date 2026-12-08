#!/usr/bin/env bash
# Run the one-off db-bootstrap Fargate task (Issue #7) and fail unless it exits 0.
# Called by `make db-bootstrap` (and `make target-up` after the data layer). Reads the task's
# cluster, definition and network from the data layer's `db_bootstrap` output.
# Optional: TF, AWS (binaries, for tests), REGION (us-west-2), DATA (data layer dir).
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
DATA=${DATA:-infra/target/data}

# Small JSON helper: field <json> <python expression on `d`>; lists print comma-joined.
field() {
  python3 -c '
import json, sys
d = json.loads(sys.argv[1])
v = eval(sys.argv[2], {"json": json, "d": d})  # globals: comprehensions see d on any Python 3
print(",".join(v) if isinstance(v, list) else ("" if v is None else v))
' "$1" "$2"
}

cfg=$("$TF" -chdir="$DATA" output -json db_bootstrap)
cluster=$(field "$cfg" 'd["cluster"]')
task_def=$(field "$cfg" 'd["task_definition"]')
container=$(field "$cfg" 'd["container"]')
log_group=$(field "$cfg" 'd["log_group"]')
log_prefix=$(field "$cfg" 'd["log_prefix"]')
network="awsvpcConfiguration={subnets=[$(field "$cfg" 'd["subnets"]')],securityGroups=[$(field "$cfg" 'd["security_groups"]')],assignPublicIp=DISABLED}"

started=$("$AWS" ecs run-task --region "$REGION" --cluster "$cluster" --task-definition "$task_def" \
  --launch-type FARGATE --count 1 --started-by make-db-bootstrap \
  --network-configuration "$network" --output json)
task_arn=$(field "$started" '(d.get("tasks") or [{}])[0].get("taskArn")')
if [ -z "$task_arn" ]; then
  echo "db-bootstrap: run-task failed: $(field "$started" 'json.dumps(d.get("failures"))' 2>/dev/null || echo "$started")" >&2
  exit 1
fi
echo "db-bootstrap: started ${task_arn##*/}, waiting for it to stop"

"$AWS" ecs wait tasks-stopped --region "$REGION" --cluster "$cluster" --tasks "$task_arn"

described=$("$AWS" ecs describe-tasks --region "$REGION" --cluster "$cluster" --tasks "$task_arn" --output json)
code=$(field "$described" "[c for c in d[\"tasks\"][0][\"containers\"] if c[\"name\"] == \"$container\"][0].get(\"exitCode\")")
reason=$(field "$described" 'd["tasks"][0].get("stoppedReason")')

# The script prints one JSON line (no secrets) on success, or its error on failure.
"$AWS" logs get-log-events --region "$REGION" --log-group-name "$log_group" \
  --log-stream-name "$log_prefix/$container/${task_arn##*/}" --query 'events[].message' --output text 2>/dev/null || true

if [ "$code" = "0" ]; then
  echo "db-bootstrap: ok"
else
  echo "db-bootstrap: FAILED (exit code: ${code:-none}; stopped reason: ${reason:-none})" >&2
  exit 1
fi
