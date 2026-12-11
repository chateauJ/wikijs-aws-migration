#!/usr/bin/env bash
# Tests for the Issue #22 scripts behind `make backup-now | drill-canary | restore-drill |
# drill-verify` (scripts/backup-now.sh, drill-wiki.sh, restore-drill.sh, drill-verify.sh), with
# fake terraform, aws, curl and node, so they make no AWS or network calls. The scenario lives in
# files under $STATE; a file of lines is answered one line per call (the last one repeats).
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/restore-drill-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
export STATE="$work" INTERVAL=0 CONNECT_IP=192.0.2.10
mkdir -p "$work/bin"

RP=arn:aws:rds:us-west-2:111122223333:snapshot:awsbackup:job-1
DB=arn:aws:rds:us-west-2:111122223333:db:wikijs

# next <file>: line n of $STATE/<file> on the nth call, the last line after that.
cat > "$work/bin/next.sh" <<'FAKE'
next() {
  local n l
  n=$(( $(cat "$STATE/n.$1" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STATE/n.$1"
  l=$(sed -n "${n}p" "$STATE/$1"); [ -n "$l" ] || l=$(tail -1 "$STATE/$1"); echo "$l"
}
FAKE

cat > "$work/bin/terraform" <<'FAKE'
#!/usr/bin/env bash
echo "terraform $*" >> "$STATE/calls.log"
case "$*" in
  *"infra/foundation output -raw backup_vault_name") echo wikijs ;;
  *"infra/foundation output -raw backup_role_arn") [ -f "$STATE/no-role" ] && exit 1; echo arn:aws:iam::111122223333:role/wikijs-backup ;;
  *"infra/target/data output -raw db_instance_arn") [ -f "$STATE/no-data" ] && exit 1; echo arn:aws:rds:us-west-2:111122223333:db:wikijs ;;
  *"infra/target/data output -raw db_instance_id") echo wikijs ;;
  *"infra/target/data plan "*) echo "Plan: 4 to add, 0 to change, 4 to destroy." ;;
  *"infra/target/data show -json restore.tfplan") cat "$STATE/plan.json" ;;
  *"infra/target/data apply -input=false restore.tfplan") [ -f "$STATE/fail.apply" ] && exit 1; echo "Apply complete!" ;;
  *"infra/target/compute output -json service")
    echo '{"cluster": "wikijs", "service": "wikijs", "target_group_arn": "arn:aws:elasticloadbalancing:us-west-2:111122223333:targetgroup/wikijs/abc"}' ;;
  *"infra/target/edge output -raw distribution_domain_name") echo d111.cloudfront.net ;;
  *"infra/target/dms output -raw replication_task_arn") [ -f "$STATE/no-dms" ] && exit 1; echo arn:aws:dms:us-west-2:111122223333:task:TASK ;;
  *"infra/legacy output -raw admin_secret_arn") echo arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/wiki/admin ;;
  *) echo "unexpected terraform $*" >&2; exit 1 ;;
esac
FAKE

# rds-states lines: "deleting old" (the old instance, created long before T0), "creating",
# "available new" (created now, after T0).
cat > "$work/bin/aws" <<'FAKE'
#!/usr/bin/env bash
echo "aws $*" >> "$STATE/calls.log"
. "$STATE/bin/next.sh"
case "$1 $2" in
  "dms describe-replication-tasks") cat "$STATE/dms-status" ;;
  "backup start-backup-job") echo JOB-1 ;;
  "backup describe-backup-job")
    echo "{\"State\": \"$(next job-states)\", \"RecoveryPointArn\": \"arn:aws:rds:us-west-2:111122223333:snapshot:awsbackup:job-1\", \"StatusMessage\": \"fake failure\"}" ;;
  "backup describe-recovery-point")
    case "$*" in
      *"--query CreationDate"*) echo 2026-12-10T09:00:00.250000-08:00 ;;
      *) [ -f "$STATE/no-rp" ] && { echo "ResourceNotFoundException" >&2; exit 254; }; cat "$STATE/rp.json" ;;
    esac ;;
  "rds describe-db-instances")
    case "$(next rds-states)" in
      "deleting old") printf 'deleting\t2026-01-01T00:00:00+00:00\n' ;;
      creating) printf 'creating\tNone\n' ;;
      "available new") python3 -c 'from datetime import datetime, timezone; print("available\t" + datetime.now(timezone.utc).isoformat())' ;;
    esac ;;
  "rds wait") ;;
  "ecs update-service") echo ecs-svc/NEW ;;
  "ecs describe-services") next svc ;;
  "elbv2 describe-target-health") next targets ;;
  "secretsmanager get-secret-value") echo '{"username": "admin@techhealth.example", "password": "fake-pw-123"}' ;;
  *) echo "unexpected aws $*" >&2; exit 1 ;;
esac
FAKE

# curl: answers "<code> <backend>" from $STATE/page, one line per call.
cat > "$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
echo "curl $*" >> "$STATE/calls.log"
. "$STATE/bin/next.sh"
read -r code who <<<"$(next page)"
printf 'HTTP/2 %s\r\n' "$code"
case "$who" in
  cloudfront) printf 'via: 1.1 abc.cloudfront.net (CloudFront)\r\n' ;;
  caddy) printf 'via: 1.1 Caddy\r\n' ;;
esac
printf '\r\n\n%s\n' "$code"
FAKE

# node (drill-wiki.js): logs the env it reads, answers as it would.
cat > "$work/bin/node" <<'FAKE'
#!/usr/bin/env bash
echo "node $* URL=$WIKI_URL IP=$WIKI_CONNECT_IP USER=$WIKI_ADMIN_EMAIL PASS=$WIKI_ADMIN_PASSWORD MODE=$MODE MARKER=$MARKER EXPECT=$EXPECT" >> "$STATE/calls.log"
case "$MODE" in
  canary) echo "{\"mode\": \"canary\", \"page\": \"canary-after-backup\", \"marker\": \"$MARKER\", \"created\": true, \"backend\": \"cloudfront\"}" ;;
  verify) cat "$STATE/verify.json" ;;
esac
FAKE
chmod +x "$work"/bin/*
echo "# test roots" > "$work/roots.pem"
export CA_ROOTS="$work/roots.pem"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
log="$work/results/restore-drill.log"
reset() {
  rm -rf "$work/results" "$work"/fail.* "$work"/no-* "$work"/n.* "$work/out.json"
  : > "$work/calls.log"
  echo stopped > "$work/dms-status"
  printf 'CREATED\nRUNNING\nRUNNING\nCOMPLETED\n' > "$work/job-states"
  echo "{\"Status\": \"COMPLETED\", \"ResourceArn\": \"$DB\"}" > "$work/rp.json"
  printf 'deleting old\ncreating\navailable new\n' > "$work/rds-states"
  cat > "$work/plan.json" <<'JSON'
{"resource_changes": [
  {"address": "aws_db_instance.main", "change": {"actions": ["delete", "create"]}},
  {"address": "aws_ecs_task_definition.bootstrap", "change": {"actions": ["delete", "create"]}},
  {"address": "aws_ecs_cluster.main", "change": {"actions": ["no-op"]}}]}
JSON
  # The forced deployment rolls out, the old one drains, then only the new one serves.
  cat > "$work/svc" <<'JSON'
{"desiredCount": 2, "deployments": [{"id": "ecs-svc/NEW", "rolloutState": "IN_PROGRESS", "runningCount": 0}, {"id": "ecs-svc/OLD", "rolloutState": "COMPLETED", "runningCount": 2}]}
{"desiredCount": 2, "deployments": [{"id": "ecs-svc/NEW", "rolloutState": "IN_PROGRESS", "runningCount": 2}, {"id": "ecs-svc/OLD", "rolloutState": "COMPLETED", "runningCount": 0}]}
{"desiredCount": 2, "deployments": [{"id": "ecs-svc/NEW", "rolloutState": "COMPLETED", "runningCount": 2}]}
JSON
  printf '["unhealthy", "unhealthy"]\n["healthy", "healthy", "draining"]\n' > "$work/targets"
  printf '200 cloudfront\n' > "$work/page"
  printf '{"mode": "verify", "seed_pages": 25, "missing": [], "duplicated": [], "canary": "canary-after-backup", "canary_absent": true, "pages": 25, "backend": "cloudfront"}\n' > "$work/verify.json"
}
target() { NODE="$work/bin/node" CURL="$work/bin/curl" make -s -C "$repo" "$@" TF="$work/bin/terraform" AWS="$work/bin/aws" RESULTS="$work/results" DRILL_JSON="$work/out.json" 2>&1; }
calls() { cat "$work/calls.log"; }
events() { awk '{print $2}' "$log" | tr '\n' ' '; }
# backup_done / canary_done: what make backup-now and make drill-canary leave in the log.
backup_done() { mkdir -p "$work/results"; echo "2026-12-10T17:00:00.250Z backup_completed $RP 2026-12-10T17:00:00.250Z" >> "$log"; }
canary_done() { echo "2026-12-10T17:05:00.000Z canary_saved canary-after-backup m-1 cloudfront" >> "$log"; }

# --- lib.sh helpers -------------------------------------------------------------------------------

# shellcheck source=scripts/lib.sh
. "$repo/scripts/lib.sh"
[ "$(utc 2026-12-10T09:00:00.250000-08:00)" = 2026-12-10T17:00:00.250Z ] || fail "utc: $(utc 2026-12-10T09:00:00.250000-08:00)"
[ -z "$(utc '')" ] || fail "utc of nothing"
mkdir -p "$work/results"; printf 'a x 1\nb y 2\nc x 3\n' > "$log"
[ "$(last_event "$log" x)" = "c x 3" ] && [ -z "$(last_event "$log" z)" ] && [ -z "$(last_event "$work/nope" x)" ] || fail "last_event"
pass "lib.sh: utc turns the CLI's local-offset times into now()'s format; last_event finds the last one"

# --- backup-now -------------------------------------------------------------------------------

# 1. The job: this DB, the foundation vault and role, deleted after a day; waits for COMPLETED.
reset
out=$(target backup-now) || fail "backup-now: $out"
grep -q "aws backup start-backup-job --region us-west-2 --backup-vault-name wikijs --resource-arn $DB --iam-role-arn arn:aws:iam::111122223333:role/wikijs-backup --lifecycle DeleteAfterDays=1" "$work/calls.log" ||
  fail "start-backup-job: $(calls)"
[ "$(grep -c 'describe-backup-job' "$work/calls.log")" = 4 ] || fail "should poll until COMPLETED: $(calls)"
[ "$(events)" = "backup_started backup_completed " ] || fail "events: $(events)"
grep -q " backup_completed $RP 2026-12-10T17:00:00.250Z$" "$log" || fail "backup_completed line: $(cat "$log")"
grep -q "recovery point: $RP" <<<"$out" && grep -q "created:        2026-12-10T17:00:00.250Z" <<<"$out" &&
  grep -q "make restore-drill BACKUP_ARN=$RP" <<<"$out" || fail "output: $out"
pass "backup-now: one job (vault wikijs, role wikijs-backup, DeleteAfterDays=1), polled to COMPLETED, ARN and UTC creation time logged"

# 2. Refused while CDC runs; nothing is started.
reset; echo running > "$work/dms-status"
out=$(target backup-now) && fail "should refuse while the DMS task runs: $out"
grep -q "DMS task is running: end CDC first" <<<"$out" || fail "message: $out"
! grep -q start-backup-job "$work/calls.log" || fail "a job was started: $(calls)"
pass "backup-now: refused while the DMS task runs"

# 3. No dms layer: nothing can run CDC, so it goes ahead.
reset; touch "$work/no-dms"
out=$(target backup-now) || fail "without dms: $out"
grep -q "the dms layer is not up, so no CDC runs" <<<"$out" || fail "message: $out"
pass "backup-now: no dms layer is fine"

# 4. A failed job fails the step with AWS Backup's message, and logs no recovery point.
reset; printf 'RUNNING\nFAILED\n' > "$work/job-states"
out=$(target backup-now) && fail "a failed job should fail: $out"
grep -q "job JOB-1 ended FAILED: fake failure" <<<"$out" || fail "message: $out"
! grep -q backup_completed "$log" || fail "logged a recovery point"
pass "backup-now: a FAILED job fails with its message"

# 5. Foundation without the role says how to add it.
reset; touch "$work/no-role"
out=$(target backup-now) && fail "should fail without the role: $out"
grep -q "make foundation-up" <<<"$out" || fail "message: $out"
pass "backup-now: a foundation without backup_role_arn points to make foundation-up"

# --- drill-canary -----------------------------------------------------------------------------------

# 6. A canary before any backup proves nothing: refused.
reset
out=$(target drill-canary) && fail "should refuse before a backup: $out"
grep -q "run 'make backup-now' first" <<<"$out" || fail "message: $out"
! grep -q '^node' "$work/calls.log" || fail "wrote anyway: $(calls)"
pass "drill-canary: refused before a backup"

# 7. Written on the target only (CloudFront's address, wiki.<domain>'s name) as legacy's admin.
reset; backup_done
out=$(target drill-canary) || fail "drill-canary: $out"
grep -q "drill-wiki.js URL=https://wiki.chaujason.dev IP=192.0.2.10 USER=admin@techhealth.example PASS=fake-pw-123 MODE=canary MARKER=[0-9]*t[0-9]*z-[0-9]* EXPECT=cloudfront" "$work/calls.log" ||
  fail "node call: $(calls)"
grep -q " canary_saved canary-after-backup [0-9]*t[0-9]*z-[0-9]* cloudfront$" "$log" || fail "canary_saved: $(cat "$log")"
grep -q "make restore-drill BACKUP_ARN=$RP" <<<"$out" || fail "next step: $out"
pass "drill-canary: through CloudFront as wiki.<domain>, legacy's admin login, canary_saved logged"

# --- restore-drill ----------------------------------------------------------------------------------

restore() { target restore-drill BACKUP_ARN="$RP" AUTO_APPROVE=1; }

# 8. The whole step: plan with the -var, apply, T1 only for the new instance, the forced
# deployment, T2 once the new tasks alone serve and the page answers from CloudFront.
reset; backup_done; canary_done
out=$(restore) || fail "restore-drill: $out"
grep -q "terraform -chdir=infra/target/data plan -input=false -out=restore.tfplan -var restore_snapshot_identifier=$RP" "$work/calls.log" ||
  fail "plan: $(calls)"
grep -q "terraform -chdir=infra/target/data apply -input=false restore.tfplan" "$work/calls.log" || fail "apply: $(calls)"
[ "$(events)" = "backup_completed canary_saved restore_t0 restore_t1 restore_ecs_deploy restore_t2 " ] || fail "events: $(events)"
grep -q " restore_t0 $RP$" "$log" && grep -q " restore_t1 wikijs$" "$log" && grep -q " restore_ecs_deploy ecs-svc/NEW$" "$log" &&
  grep -q " restore_t2 /on-call/post-incident-review$" "$log" || fail "log: $(cat "$log")"
[ "$(grep -c 'rds describe-db-instances' "$work/calls.log")" -ge 3 ] || fail "T1 should skip the old and the creating instance: $(calls)"
python3 - "$log" <<'PY' || fail "times out of order: $(cat "$log")"
import sys
t = {l.split()[1]: l.split()[0] for l in open(sys.argv[1])}
assert t["restore_t0"] < t["restore_t1"] <= t["restore_ecs_deploy"] < t["restore_t2"], t
PY
grep -q "aws ecs update-service --region us-west-2 --cluster wikijs --service wikijs --force-new-deployment" "$work/calls.log" || fail "deployment: $(calls)"
[ "$(grep -c 'ecs describe-services' "$work/calls.log")" -ge 3 ] || fail "T2 before the old deployment was gone: $(calls)"
grep -q "curl .*--connect-to ::d111.cloudfront.net .*https://wiki.chaujason.dev/on-call/post-incident-review" "$work/calls.log" || fail "page check: $(calls)"
grep -q "the plan replaces the database" <<<"$out" && grep -q "database recovery time (T1 - T0): [0-9.]* s" <<<"$out" &&
  grep -q "service recovery time  (T2 - T0): [0-9.]* s" <<<"$out" && grep -q "recovery point (T0 - backup created 2026-12-10T17:00:00.250Z)" <<<"$out" ||
  fail "summary: $out"
pass "restore-drill: -var plan, apply, T1 for the restored instance only, forced deployment, T2 once it alone serves; T0 < T1 < T2"

# 9. Each check refuses before anything changes.
refused() { # refused <what> <message>
  local out; out=$(restore) && fail "$1: should refuse: $out"
  grep -q -- "$2" <<<"$out" || fail "$1: message: $out"
  ! grep -q "apply -input=false" "$work/calls.log" || fail "$1: applied: $(calls)"
  ! grep -q restore_t0 "$log" || fail "$1: T0 logged"
}
reset; backup_done; canary_done; echo running > "$work/dms-status"
refused "DMS running" "DMS task is running"
! grep -q " plan " "$work/calls.log" || fail "planned while DMS ran"
reset; backup_done; canary_done; echo '{"Status": "PARTIAL", "ResourceArn": "'$DB'"}' > "$work/rp.json"
refused "a partial recovery point" "status is PARTIAL, not COMPLETED"
reset; backup_done; canary_done; echo '{"Status": "COMPLETED", "ResourceArn": "arn:aws:rds:us-west-2:111122223333:db:other"}' > "$work/rp.json"
refused "another DB's backup" "is of arn:aws:rds:us-west-2:111122223333:db:other, not this DB"
reset; backup_done; canary_done; touch "$work/no-rp"
refused "an unknown ARN" "is not a recovery point in vault wikijs"
reset; mkdir -p "$work/results"; canary_done; backup_done
refused "a canary from before the backup" "no canary saved after that backup"
reset; backup_done; canary_done
echo '{"resource_changes": [{"address": "aws_db_instance.main", "change": {"actions": ["update"]}}]}' > "$work/plan.json"
refused "a plan that doesn't replace the DB" "does not replace aws_db_instance.main (update)"
pass "restore-drill: refused, before any apply, for DMS running, a non-COMPLETED or foreign or unknown recovery point, no canary after the backup, and a plan without the replace"

# 10. Without AUTO_APPROVE it asks; anything but y changes nothing.
reset; backup_done; canary_done
out=$(echo n | NODE="$work/bin/node" CURL="$work/bin/curl" make -s -C "$repo" restore-drill BACKUP_ARN="$RP" \
  TF="$work/bin/terraform" AWS="$work/bin/aws" RESULTS="$work/results" 2>&1) && fail "should abort: $out"
grep -q "aborted, nothing changed" <<<"$out" || fail "message: $out"
! grep -q "apply -input=false" "$work/calls.log" || fail "applied: $(calls)"
pass "restore-drill: asks first, and a no applies nothing"

# 11. A failed apply stops after T0 and says where things stand.
reset; backup_done; canary_done; touch "$work/fail.apply"
out=$(restore) && fail "a failed apply should fail: $out"
grep -q "the apply failed after T0: the drill DB may be gone" <<<"$out" || fail "message: $out"
[ "$(events)" = "backup_completed canary_saved restore_t0 " ] || fail "events: $(events)"
pass "restore-drill: a failed apply stops at T0 with what to do next"

# 12. A failed deployment fails the step without T2.
reset; backup_done; canary_done
echo '{"desiredCount": 2, "deployments": [{"id": "ecs-svc/NEW", "rolloutState": "FAILED", "rolloutStateReason": "tasks failed to start", "runningCount": 0}]}' > "$work/svc"
out=$(restore) && fail "a failed deployment should fail: $out"
grep -q "the forced deployment tasks failed to start" <<<"$out" || fail "message: $out"
! grep -q restore_t2 "$log" || fail "T2 logged"
pass "restore-drill: a FAILED deployment fails without T2"

# 13. A page answered by legacy is not the target coming back: T2 waits for CloudFront.
reset; backup_done; canary_done; printf '200 caddy\n503 cloudfront\n200 cloudfront\n' > "$work/page"
out=$(restore) || fail "restore-drill: $out"
[ "$(grep -c '^curl' "$work/calls.log")" = 3 ] || fail "should poll the page until CloudFront answers 200: $(calls)"
pass "restore-drill: T2 needs a 200 from CloudFront (not legacy, not a 503)"

# --- drill-verify -----------------------------------------------------------------------------------

drill_log() { # a finished drill with known times
  mkdir -p "$work/results"
  cat > "$log" <<EOF
2026-12-10T16:59:00.000Z backup_started JOB-1
2026-12-10T17:00:10.000Z backup_completed $RP 2026-12-10T17:00:00.250Z
2026-12-10T17:05:00.000Z canary_saved canary-after-backup m-1 cloudfront
2026-12-10T17:10:00.250Z restore_t0 $RP
2026-12-10T17:22:30.500Z restore_t1 wikijs
2026-12-10T17:23:00.000Z restore_ecs_deploy ecs-svc/NEW
2026-12-10T17:25:45.750Z restore_t2 /on-call/post-incident-review
EOF
}

# 14. The results JSON: times, the three measures, the canary and seed results.
reset; drill_log
out=$(target drill-verify) || fail "drill-verify: $out"
grep -q '^node .*MODE=verify .*EXPECT=cloudfront' "$work/calls.log" || fail "verify call: $(calls)"
python3 - "$work/out.json" "$RP" <<'PY' || fail "json: $(cat "$work/out.json")"
import json, sys
r, rp = json.load(open(sys.argv[1])), sys.argv[2]
assert r["recovery_point"] == {"arn": rp, "created": "2026-12-10T17:00:00.250Z"}, r
assert r["canary"] == {"path": "canary-after-backup", "marker": "m-1", "saved": "2026-12-10T17:05:00.000Z", "absent_after_restore": True}, r
assert (r["t0_restore_started"], r["t1_db_available"], r["t2_service_recovered"]) == (
    "2026-12-10T17:10:00.250Z", "2026-12-10T17:22:30.500Z", "2026-12-10T17:25:45.750Z"), r
assert (r["db_recovery_s"], r["service_recovery_s"], r["recovery_point_s"]) == (750.25, 945.5, 600.0), r
assert r["seed_pages"] == {"expected": 25, "missing": [], "duplicated": [], "all_present": True}, r
assert r["checked_via"] == "cloudfront" and r["pass"] is True and r["issue"] == 22, r
PY
grep -q "drill-verify: PASS" <<<"$out" && grep -q "database recovery 750.25 s, service recovery 945.5 s, recovery point 600.0 s" <<<"$out" || fail "output: $out"
pass "drill-verify: JSON with the recovery point, canary, T0-T2, recovery times 750.25/945.5 s, recovery point 600 s, PASS"

# 15. A canary that came back, or a missing seed page, fails, and the JSON says so.
reset; drill_log
printf '{"mode": "verify", "seed_pages": 25, "missing": ["on-call/escalation-paths"], "duplicated": [], "canary": "canary-after-backup", "canary_absent": false, "pages": 25, "backend": "cloudfront"}\n' > "$work/verify.json"
out=$(target drill-verify) && fail "should fail: $out"
python3 -c 'import json, sys; r = json.load(open(sys.argv[1])); assert r["pass"] is False and r["canary"]["absent_after_restore"] is False and not r["seed_pages"]["all_present"], r' "$work/out.json" ||
  fail "json: $(cat "$work/out.json")"
grep -q "STILL THERE" <<<"$out" && grep -q "missing \['on-call/escalation-paths'\]" <<<"$out" && grep -q "drill-verify: FAIL" <<<"$out" || fail "output: $out"
pass "drill-verify: a returned canary or a missing seed page fails, with pass=false in the JSON"

# 16. An unfinished drill writes nothing.
reset; drill_log; sed -i.bak '/restore_t2/d' "$log"
out=$(target drill-verify) && fail "should fail without T2: $out"
grep -q "no restore_t2 after restore_t0" <<<"$out" || fail "message: $out"
[ ! -f "$work/out.json" ] || fail "wrote JSON for an unfinished drill"
reset; drill_log; sed -i.bak '/canary_saved/d' "$log"
out=$(target drill-verify) && fail "should fail without a canary: $out"
grep -q "no canary_saved between the backup and the restore" <<<"$out" || fail "message: $out"
pass "drill-verify: no JSON without T2 or without a canary between backup and restore"
