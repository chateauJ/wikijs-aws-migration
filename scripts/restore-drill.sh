#!/usr/bin/env bash
# `make restore-drill BACKUP_ARN=<recovery point ARN>` (#22, ADR-001 Amendment 2 steps 4-6), the
# "incident": replaces the target RDS instance with one restored from the recovery point, through
# Terraform (infra/target/data with -var restore_snapshot_identifier=<ARN>, never tfvars), then
# forces a new ECS deployment so Wiki.js reconnects. Stamps into $DRILL_LOG:
#   restore_t0 <ARN>                     T0: the apply starts (Terraform destroys the DB first)
#   restore_t1 <DB identifier>           T1: RDS first reports the restored instance (created
#                                        after T0) available; polled while the apply runs
#   restore_ecs_deploy <deployment id>   the forced deployment
#   restore_t2 <page>                    T2: that deployment alone serves at its desired count,
#                                        every ALB target is healthy, and a seed page answers 200
#                                        from CloudFront for wiki.<domain>
# Refuses unless: the DMS task is stopped (step 1); BACKUP_ARN is a COMPLETED recovery point of
# this DB in the foundation vault, and the backup_completed in $DRILL_LOG; a canary was saved
# after it (`make drill-canary`, step 3); the plan replaces aws_db_instance.main. Then asks before
# applying (AUTO_APPROVE=1 doesn't). Destructive by design (the real recovery path): if the
# restore fails, the drill DB is gone until the next rebuild (seed + DMS).
# Needs: BACKUP_ARN, DRILL_LOG, SITE_HOST. Optional: TF, AWS, CURL (binaries, for tests), REGION,
#   FOUNDATION, DATA, COMPUTE, EDGE, DMS_DIR (stack dirs), DRILL_PAGE (/on-call/post-incident-review),
#   RESTORE_TIMEOUT (s, 3600), SERVICE_TIMEOUT (s, 900), INTERVAL (s between polls, 5), AUTO_APPROVE.
set -euo pipefail

: "${BACKUP_ARN:?set BACKUP_ARN to the recovery point ARN that make backup-now printed}"
: "${DRILL_LOG:?set DRILL_LOG}" "${SITE_HOST:?set SITE_HOST}"
TF=${TF:-terraform}
AWS=${AWS:-aws}
CURL=${CURL:-curl}
REGION=${REGION:-us-west-2}
FOUNDATION=${FOUNDATION:-infra/foundation}
DATA=${DATA:-infra/target/data}
COMPUTE=${COMPUTE:-infra/target/compute}
EDGE=${EDGE:-infra/target/edge}
DMS_DIR=${DMS_DIR:-infra/target/dms}
DRILL_PAGE=${DRILL_PAGE:-/on-call/post-incident-review}
RESTORE_TIMEOUT=${RESTORE_TIMEOUT:-3600}
SERVICE_TIMEOUT=${SERVICE_TIMEOUT:-900}
INTERVAL=${INTERVAL:-5}

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
say() { echo "restore-drill: $*"; }
die() { echo "restore-drill: $*" >&2; exit 1; }

# --- Checks (nothing changes until they all pass) ------------------------------------------------

require_dms_stopped restore-drill
vault=$("$TF" -chdir="$FOUNDATION" output -raw backup_vault_name)
db_arn=$("$TF" -chdir="$DATA" output -raw db_instance_arn 2>/dev/null) ||
  die "the data layer is not up (no db_instance_arn output)"
id=$("$TF" -chdir="$DATA" output -raw db_instance_id)
service=$("$TF" -chdir="$COMPUTE" output -json service 2>/dev/null) || die "the compute layer is not up"
cluster=$(field "$service" 'd["cluster"]')
svc=$(field "$service" 'd["service"]')
tg=$(field "$service" 'd["target_group_arn"]')
cf=$("$TF" -chdir="$EDGE" output -raw distribution_domain_name 2>/dev/null) || die "the edge layer is not up"

rp=$("$AWS" backup describe-recovery-point --region "$REGION" --backup-vault-name "$vault" \
  --recovery-point-arn "$BACKUP_ARN" --output json 2>/dev/null) ||
  die "$BACKUP_ARN is not a recovery point in vault $vault"
[ "$(field "$rp" 'd["Status"]')" = COMPLETED ] || die "recovery point status is $(field "$rp" 'd["Status"]'), not COMPLETED"
[ "$(field "$rp" 'd["ResourceArn"]')" = "$db_arn" ] ||
  die "the recovery point is of $(field "$rp" 'd["ResourceArn"]'), not this DB ($db_arn)"

backup_line=$(awk -v a="$BACKUP_ARN" '$2 == "backup_completed" && $3 == a {n = NR} END {print n + 0}' "$DRILL_LOG" 2>/dev/null || echo 0)
canary_line=$(awk '$2 == "canary_saved" {n = NR} END {print n + 0}' "$DRILL_LOG" 2>/dev/null || echo 0)
[ "$backup_line" -gt 0 ] || die "$DRILL_LOG has no backup_completed for $BACKUP_ARN (make backup-now writes it)"
[ "$canary_line" -gt "$backup_line" ] ||
  die "no canary saved after that backup: run 'make drill-canary' first, or the drill proves no data loss"
say "recovery point $BACKUP_ARN: COMPLETED, of $db_arn; canary saved after it"

plan="$DATA/restore.tfplan"
"$TF" -chdir="$DATA" plan -input=false -out=restore.tfplan -var "restore_snapshot_identifier=$BACKUP_ARN"
actions=$("$TF" -chdir="$DATA" show -json restore.tfplan | python3 -c '
import json, sys
p = json.load(sys.stdin)
for r in p.get("resource_changes", []):
    a = r["change"]["actions"]
    if a != ["no-op"] and a != ["read"]:
        print(r["address"], "/".join(a))')
db_action=$(awk '$1 == "aws_db_instance.main" {print $2}' <<<"$actions")
if [ "$db_action" != delete/create ]; then
  rm -f "$plan"
  die "the plan does not replace aws_db_instance.main (${db_action:-no change}); is the DB already restored from this recovery point?"
fi
say "the plan replaces the database (destroy, then restore): $(awk '{print $1 " (" $2 ")"}' <<<"$actions" | paste -sd, - | sed 's/,/, /g')"

if [ "${AUTO_APPROVE:-}" != 1 ]; then
  read -r -p "Destroy RDS $id and restore it from $BACKUP_ARN? [y/N] " ans
  [ "$ans" = y ] || { rm -f "$plan"; die "aborted, nothing changed"; }
fi

# --- T0 -> T1: the restore -----------------------------------------------------------------------

t0=$(stamp "$DRILL_LOG" restore_t0 "$BACKUP_ARN" | awk '{print $1}')
say "T0 $t0: applying"

# T1 watcher: the first time RDS reports an instance created after T0 as available.
t1_file=$(mktemp "${TMPDIR:-/tmp}/restore-drill-t1.XXXXXX")
watch_t1() {
  local deadline=$((SECONDS + RESTORE_TIMEOUT)) status created
  while [ "$SECONDS" -lt "$deadline" ]; do
    read -r status created < <("$AWS" rds describe-db-instances --region "$REGION" --db-instance-identifier "$id" \
      --query 'DBInstances[0].[DBInstanceStatus,InstanceCreateTime]' --output text 2>/dev/null || echo "none None")
    if [ "$status" = available ] && [ "${created:-None}" != None ] && [[ "$(utc "$created")" > "$t0" ]]; then
      now > "$t1_file"
      return 0
    fi
    sleep "$INTERVAL"
  done
}
watch_t1 &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true; rm -f "$t1_file"' EXIT

if ! "$TF" -chdir="$DATA" apply -input=false restore.tfplan; then
  die "the apply failed after T0: the drill DB may be gone until the next rebuild. Fix the cause, then run 'make restore-drill BACKUP_ARN=$BACKUP_ARN' again, or 'make down'"
fi
rm -f "$plan"
"$AWS" rds wait db-instance-available --region "$REGION" --db-instance-identifier "$id"
wait "$watcher" || true
[ -s "$t1_file" ] || die "RDS never reported $id, created after T0, as available"
t1=$(cat "$t1_file")
echo "$t1 restore_t1 $id" >> "$DRILL_LOG"
say "T1 $t1: $id restored and available ($(elapsed "$t0" "$t1") s after T0)"

# --- T1 -> T2: Wiki.js back on the restored DB --------------------------------------------------

dep=$("$AWS" ecs update-service --region "$REGION" --cluster "$cluster" --service "$svc" --force-new-deployment \
  --query 'service.deployments[?status==`PRIMARY`] | [0].id' --output text)
stamp "$DRILL_LOG" restore_ecs_deploy "$dep" >/dev/null
say "forced a new deployment of $cluster/$svc ($dep)"

bundle=$(mktemp "${TMPDIR:-/tmp}/restore-drill-ca.XXXXXX")
trap 'kill "$watcher" 2>/dev/null || true; rm -f "$t1_file" "$bundle"' EXIT
ca_bundle "$bundle"

# service_state: `ready`, `failed <why>` or `waiting <why>`.
service_state() {
  local s h out code who
  s=$("$AWS" ecs describe-services --region "$REGION" --cluster "$cluster" --services "$svc" --query 'services[0]' --output json)
  h=$("$AWS" elbv2 describe-target-health --region "$REGION" --target-group-arn "$tg" \
    --query 'TargetHealthDescriptions[].TargetHealth.State' --output json)
  python3 - "$s" "$h" "$dep" <<'PY' || return 0
import json, sys
s, health, dep = json.loads(sys.argv[1]), json.loads(sys.argv[2]), sys.argv[3]
mine = [d for d in s["deployments"] if d["id"] == dep]
if mine and mine[0].get("rolloutState") == "FAILED":
    print("failed", mine[0].get("rolloutStateReason", "deployment failed")); sys.exit(1)
want = s["desiredCount"]
others = [d["id"] for d in s["deployments"] if d["id"] != dep]
healthy = health.count("healthy")
if others or not mine or mine[0].get("rolloutState") != "COMPLETED" or mine[0]["runningCount"] != want or want < 1:
    print("waiting", f"deployment {mine[0].get('rolloutState') if mine else 'missing'}, "
          f"{mine[0]['runningCount'] if mine else 0}/{want} running, {len(others)} older deployment(s)"); sys.exit(1)
if healthy < want or any(x not in ("healthy", "draining") for x in health):
    print("waiting", f"targets {','.join(health) or 'none'}"); sys.exit(1)
PY
  out=$("$CURL" -s -o /dev/null -D - --cacert "$bundle" --max-time 10 --connect-to "::$cf" \
    -w '\n%{http_code}\n' "https://$SITE_HOST$DRILL_PAGE" 2>/dev/null | tr -d '\r' || true)
  code=$(tail -1 <<<"$out")
  who=$(backend <<<"$out")
  if [ "$code" = 200 ] && [ "$who" = cloudfront ]; then echo ready; else echo "waiting $DRILL_PAGE: ${code:-000} from $who"; fi
}

deadline=$((SECONDS + SERVICE_TIMEOUT))
last=""
while :; do
  state=$(service_state)
  case "$state" in
    ready) break ;;
    failed*) die "the forced deployment ${state#failed }" ;;
  esac
  [ "$state" = "$last" ] || say "${state#waiting }"
  last=$state
  [ "$SECONDS" -lt "$deadline" ] || die "Wiki.js is not back after $SERVICE_TIMEOUT s (${state#waiting })"
  sleep "$INTERVAL"
done
t2=$(stamp "$DRILL_LOG" restore_t2 "$DRILL_PAGE" | awk '{print $1}')
created=$(awk -v a="$BACKUP_ARN" '$2 == "backup_completed" && $3 == a {c = $4} END {print c}' "$DRILL_LOG")
say "T2 $t2: the new tasks alone serve, targets healthy, $DRILL_PAGE answers 200 from CloudFront"
say "database recovery time (T1 - T0): $(elapsed "$t0" "$t1") s"
say "service recovery time  (T2 - T0): $(elapsed "$t0" "$t2") s"
say "recovery point (T0 - backup created $created): $(elapsed "$created" "$t0") s"
say "next: make drill-verify"
