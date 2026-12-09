#!/usr/bin/env bash
# `make migrate-status` (Issue #9): where the DMS migration stands.
#   task        status, and why it stopped or failed
#   full load   progress and table counts
#   tables      load state, validation state, rows loaded, changes applied by CDC
#   CDC latency AWS/DMS CDCLatencySource and CDCLatencyTarget, latest minute (seconds)
#   Wiki.js     the target service's desired/running tasks (0 = parked for the migration)
# Optional: TF, AWS (binaries, for tests), REGION, DMS_DIR, COMPUTE (stack dirs),
#   NOW (ISO time, for tests).
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
DMS_DIR=${DMS_DIR:-infra/target/dms}
COMPUTE=${COMPUTE:-infra/target/compute}

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

task=$("$TF" -chdir="$DMS_DIR" output -raw replication_task_arn 2>/dev/null) ||
  { echo "migrate-status: the dms layer is not up" >&2; exit 1; }
instance_id=$("$TF" -chdir="$DMS_DIR" output -raw replication_instance_id)

j=$("$AWS" dms describe-replication-tasks --region "$REGION" \
  --filters "Name=replication-task-arn,Values=$task" --query 'ReplicationTasks[0]' --output json)
echo "task:        $(field "$j" 'd["ReplicationTaskIdentifier"]') $(field "$j" 'd["Status"]') $(field "$j" '" ".join(x for x in (d.get("StopReason"), d.get("LastFailureMessage")) if x)')"
echo "full load:   $(field "$j" '"{}% | tables loaded {} loading {} queued {} errored {}".format(
  *((d.get("ReplicationTaskStats") or {}).get(k, 0) for k in
    ("FullLoadProgressPercent", "TablesLoaded", "TablesLoading", "TablesQueued", "TablesErrored")))')"

tables=$("$AWS" dms describe-table-statistics --region "$REGION" --replication-task-arn "$task" \
  --query 'TableStatistics' --output json 2>/dev/null || echo '[]')
python3 - "$tables" <<'PY'
import json, sys
from collections import Counter
t = json.loads(sys.argv[1])
def tally(key):
    return ", ".join(f"{n} {s}" for s, n in sorted(Counter(x.get(key, "-") for x in t).items())) or "none yet"
def total(key):
    return sum(x.get(key, 0) for x in t)
print("tables:      " + tally("TableState"))
print("validation:  " + tally("ValidationState") + (f" | failed records {total('ValidationFailedRecords')}" if t else ""))
print(f"rows:        full load {total('FullLoadRows')} | CDC inserts {total('Inserts')} "
      f"updates {total('Updates')} deletes {total('Deletes')}")
PY

# CDC latency. The metrics carry the instance and task as dimensions; list them rather than
# guess the task dimension's value, and keep this task's (the instance name is reused every
# session, so older tasks' metrics are listed too).
metrics=$("$AWS" cloudwatch list-metrics --region "$REGION" --namespace AWS/DMS --metric-name CDCLatencyTarget \
  --dimensions "Name=ReplicationInstanceIdentifier,Value=$instance_id" --output json)
task_dim=$(python3 - "$metrics" "${task##*:}" "$(field "$j" 'd["ReplicationTaskIdentifier"]')" <<'PY'
import json, sys
metrics, wanted = json.loads(sys.argv[1])["Metrics"], sys.argv[2:]
print(next((x["Value"] for m in metrics for x in m["Dimensions"]
            if x["Name"] == "ReplicationTaskIdentifier" and x["Value"] in wanted), ""))
PY
)
latency="no datapoints yet (DMS publishes them a few minutes after CDC starts)"
if [ -n "$task_dim" ]; then
  window=$(python3 -c '
import sys
from datetime import datetime, timedelta, timezone
now = datetime.fromisoformat(sys.argv[1]) if sys.argv[1] else datetime.now(timezone.utc)
print((now - timedelta(minutes=10)).isoformat(), now.isoformat())' "${NOW:-}")
  parts=()
  for m in CDCLatencySource CDCLatencyTarget; do
    pts=$("$AWS" cloudwatch get-metric-statistics --region "$REGION" --namespace AWS/DMS --metric-name "$m" \
      --dimensions "Name=ReplicationInstanceIdentifier,Value=$instance_id" "Name=ReplicationTaskIdentifier,Value=$task_dim" \
      --start-time "${window% *}" --end-time "${window#* }" --period 60 --statistics Maximum --output json)
    parts+=("${m#CDCLatency} $(field "$pts" 'max(d["Datapoints"], key=lambda p: p["Timestamp"])["Maximum"] if d["Datapoints"] else "-"')s")
  done
  latency="${parts[*]} (max over the latest minute)"
fi
echo "CDC latency: $latency"

service=$("$TF" -chdir="$COMPUTE" output -json service 2>/dev/null || echo '{}')
if [ "$service" != '{}' ]; then
  s=$("$AWS" ecs describe-services --region "$REGION" --cluster "$(field "$service" 'd["cluster"]')" \
    --services "$(field "$service" 'd["service"]')" --query 'services[0]' --output json)
  echo "Wiki.js:     desired $(field "$s" 'd["desiredCount"]'), running $(field "$s" 'd["runningCount"]')$(
    [ "$(field "$s" 'd["desiredCount"]')" = 0 ] && echo ' (parked for the migration)')"
fi
