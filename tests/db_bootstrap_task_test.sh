#!/usr/bin/env bash
# Tests for scripts/db-bootstrap.sh (via `make db-bootstrap`) with fake terraform and aws
# binaries, so it makes no AWS calls.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/db-bootstrap-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

cat > "$work/terraform" <<'FAKE'
#!/usr/bin/env bash
[[ "$*" == *"output -json db_bootstrap"* ]] || { echo "unexpected terraform $*" >&2; exit 1; }
cat <<'JSON'
{"cluster":"wikijs","task_definition":"arn:aws:ecs:us-west-2:111122223333:task-definition/wikijs-db-bootstrap:3",
 "container":"db-bootstrap","subnets":["subnet-a","subnet-b"],"security_groups":["sg-app"],
 "log_group":"/ecs/wikijs-db-bootstrap","log_prefix":"db-bootstrap"}
JSON
FAKE

# Scenario in $SCENARIO: ok | exit1 | nostart | runfail
cat > "$work/aws" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$STATE/aws.log"
arn=arn:aws:ecs:us-west-2:111122223333:task/wikijs/abc123
case "$1 $2" in
  "ecs run-task")
    if [ "$SCENARIO" = runfail ]; then echo '{"tasks":[],"failures":[{"reason":"RESOURCE:ENI"}]}'
    else echo "{\"tasks\":[{\"taskArn\":\"$arn\"}],\"failures\":[]}"; fi ;;
  "ecs wait") ;;
  "ecs describe-tasks")
    case "$SCENARIO" in
      ok)      echo '{"tasks":[{"stoppedReason":"Essential container in task exited","containers":[{"name":"db-bootstrap","exitCode":0}]}]}' ;;
      exit1)   echo '{"tasks":[{"stoppedReason":"Essential container in task exited","containers":[{"name":"db-bootstrap","exitCode":1}]}]}' ;;
      nostart) echo '{"tasks":[{"stoppedReason":"CannotPullContainerError: pull access denied","containers":[{"name":"db-bootstrap"}]}]}' ;;
    esac ;;
  "logs get-log-events")
    [ "$SCENARIO" = ok ] && echo '{"role":"wikijs","role_created":true,"app_login_tls":true}'
    [ "$SCENARIO" = exit1 ] && echo 'db-bootstrap failed: password authentication failed'
    true ;;
  *) echo "unexpected aws $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$work/terraform" "$work/aws"
export STATE="$work"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
run() {
  : > "$work/aws.log"
  SCENARIO=$1 make -s -C "$repo" db-bootstrap TF="$work/terraform" AWS="$work/aws" 2>&1
}

# 1. Success: runs in the app subnets with the app SG, no public IP; waits; prints the result.
out=$(run ok) || fail "ok scenario failed: $out"
grep -q "ecs run-task --region us-west-2 --cluster wikijs --task-definition arn:aws:ecs:us-west-2:111122223333:task-definition/wikijs-db-bootstrap:3 --launch-type FARGATE" "$work/aws.log" \
  || fail "run-task call: $(cat "$work/aws.log")"
grep -q "awsvpcConfiguration={subnets=\[subnet-a,subnet-b\],securityGroups=\[sg-app\],assignPublicIp=DISABLED}" "$work/aws.log" || fail "network config: $(cat "$work/aws.log")"
grep -q "ecs wait tasks-stopped .*--tasks arn:aws:ecs:us-west-2:111122223333:task/wikijs/abc123" "$work/aws.log" || fail "no wait for the task"
grep -q -- "--log-stream-name db-bootstrap/db-bootstrap/abc123" "$work/aws.log" || fail "wrong log stream"
grep -q '"app_login_tls":true' <<<"$out" || fail "result not printed: $out"
grep -q "db-bootstrap: ok" <<<"$out" || fail "no ok line: $out"
pass "runs the task privately, waits, prints its result"

# 2. Container exits non-zero: fail, with the script's error.
if out=$(run exit1); then fail "accepted exit code 1"; fi
grep -q "exit code: 1" <<<"$out" && grep -q "password authentication failed" <<<"$out" || fail "exit1 output: $out"
pass "fails on a non-zero exit code and shows the error"

# 3. Container never started (no exit code): fail with the stopped reason.
if out=$(run nostart); then fail "accepted a task that never started"; fi
grep -q "exit code: none; stopped reason: CannotPullContainerError" <<<"$out" || fail "nostart output: $out"
pass "fails when the container never started"

# 4. run-task returns failures: fail before waiting.
if out=$(run runfail); then fail "accepted a run-task failure"; fi
grep -q "RESOURCE:ENI" <<<"$out" || fail "runfail output: $out"
! grep -q "ecs wait" "$work/aws.log" || fail "waited for a task that never started"
pass "fails on run-task failures"
