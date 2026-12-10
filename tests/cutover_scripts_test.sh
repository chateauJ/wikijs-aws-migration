#!/usr/bin/env bash
# Tests for the Issue #10 scripts behind `make cutover | rollback | dns-weights | probe |
# probe-summary | site-check | loadtest` (scripts/cutover.sh, rollback.sh, dns-weights.sh,
# probe.sh, site-check.sh, loadtest.sh, and lib.sh's backend), with fake terraform, aws, curl
# and docker, so they make no AWS or network calls. The steps cutover.sh reuses from #9
# (verify-data, legacy-sql, cdc-lag, migrate-stop) have their own tests; here they are stubs
# that log their calls. The scenario lives in files under $STATE.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/cutover-scripts-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
export STATE="$work" INTERVAL=0
mkdir -p "$work/bin"

cat > "$work/bin/terraform" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  *"output -raw hosted_zone_id") [ -f "$STATE/no-edge" ] && exit 1; echo Z0HOSTEDZONE ;;
  *"output -json aws_record") echo '{"fqdn": "wiki.example.dev", "set_identifier": "aws", "weight": 0}' ;;
  *"output -raw distribution_domain_name") echo d111.cloudfront.net ;;
  *"output -raw replication_task_arn") echo arn:aws:dms:us-west-2:111122223333:task:TASK ;;
  *"output -raw min_tasks") cat "$STATE/min_tasks" ;;
  *"output -raw admin_secret_arn") echo arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/wiki/admin ;;
  *) echo "unexpected terraform $*" >&2; exit 1 ;;
esac
FAKE

# route53: the zone holds the two weighted records at the weights in $STATE/weights ("<legacy>
# <aws>"), plus records the scripts must leave alone; a change batch is kept as $STATE/batch.json
# and applied to $STATE/weights.
cat > "$work/bin/aws" <<'FAKE'
#!/usr/bin/env bash
echo "aws $*" >> "$STATE/calls.log"
case "$1 $2" in
  "route53 list-resource-record-sets")
    read -r lw aw < "$STATE/weights"
    lw_rec='{"Name": "wiki.example.dev.", "Type": "A", "SetIdentifier": "legacy", "Weight": '$lw', "TTL": 60, "ResourceRecords": [{"Value": "198.51.100.7"}]}'
    aw_rec='{"Name": "wiki.example.dev.", "Type": "A", "SetIdentifier": "aws", "Weight": '$aw', "AliasTarget": {"HostedZoneId": "Z2FDTNDATAQYW2", "DNSName": "d111.cloudfront.net.", "EvaluateTargetHealth": false}}'
    other='{"Name": "wiki.example.dev.", "Type": "TXT", "TTL": 300, "ResourceRecords": [{"Value": "\"x\""}]}, {"Name": "x.example.dev.", "Type": "A", "SetIdentifier": "legacy", "Weight": 5, "TTL": 60, "ResourceRecords": [{"Value": "192.0.2.1"}]}'
    recs="$other"
    [ -f "$STATE/no-legacy-record" ] || recs="$recs, $lw_rec"
    [ -f "$STATE/no-aws-record" ] || recs="$recs, $aw_rec"
    echo "{\"ResourceRecordSets\": [$recs]}" ;;
  "route53 change-resource-record-sets")
    batch=""; prev=""
    for a in "$@"; do [ "$prev" = --change-batch ] && batch=$a; prev=$a; done
    printf '%s' "$batch" > "$STATE/batch.json"
    python3 -c '
import json, sys
c = {x["ResourceRecordSet"]["SetIdentifier"]: x["ResourceRecordSet"]["Weight"] for x in json.load(open(sys.argv[1]))["Changes"]}
print(c["legacy"], c["aws"])' "$STATE/batch.json" > "$STATE/weights"
    echo /change/C0FLIP ;;
  "route53 wait") ;;
  "dms describe-replication-tasks") cat "$STATE/status" ;;
  "dms describe-table-statistics") cat "$STATE/tables" ;;
  "secretsmanager get-secret-value") echo '{"username": "admin@techhealth.example", "password": "fake-pw-123"}' ;;
  *) echo "unexpected aws $*" >&2; exit 1 ;;
esac
FAKE

# curl: answers with the status in $STATE/code (200) and the headers in $STATE/headers.<n> for
# the nth call (the last one repeats), or $STATE/headers; code 000 exits 28 (a timeout).
cat > "$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
echo "curl $*" >> "$STATE/curl.log"
n=$(wc -l < "$STATE/curl.log" | tr -d ' ')
code=$(sed -n "${n}p" "$STATE/codes" 2>/dev/null); [ -n "$code" ] || code=$(tail -1 "$STATE/codes" 2>/dev/null || echo 200)
h=$(sed -n "${n}p" "$STATE/backends" 2>/dev/null); [ -n "$h" ] || h=$(tail -1 "$STATE/backends" 2>/dev/null || echo cloudfront)
[ "$code" = 000 ] && exit 28
case "$*" in
  *" -D - "*)
    printf 'HTTP/2 %s\r\n' "$code"
    case "$h" in
      cloudfront) printf 'via: 1.1 abc.cloudfront.net (CloudFront)\r\nx-cache: Miss from cloudfront\r\n' ;;
      cfid) printf 'x-amz-cf-id: abc==\r\n' ;;
      caddy) printf 'via: 1.1 Caddy\r\n' ;; # Caddy 2.11: no Server header
    esac
    printf '\r\n'
    case "$*" in *"%{remote_ip}"*) printf '\n%s 192.0.2.10 0.050\n' "$code" ;; *) printf '\n%s\n' "$code" ;; esac ;;
  *) printf '%s' "$code" ;; # -w '%{http_code}' alone
esac
FAKE

# The #9 steps: log the call (with the env site-check and cdc-lag read), run cdc-lag's
# BEFORE_EDIT hook as cdc-lag would, print $STATE/out.<name>, fail if $STATE/fail.<name> exists.
cat > "$work/bin/step" <<'FAKE'
#!/usr/bin/env bash
name=$(basename "$0")
echo "$name $* EXPECT=${EXPECT:-} VIA=${VIA:-} SITE_HOST=${SITE_HOST:-} BEFORE_EDIT=${BEFORE_EDIT:-}" >> "$STATE/calls.log"
if [ "$name" = cdc-lag ] && [ -n "${BEFORE_EDIT:-}" ]; then "$BEFORE_EDIT" || exit 1; fi
[ -f "$STATE/out.$name" ] && cat "$STATE/out.$name"
[ -f "$STATE/fail.$name" ] && { echo "$name: failed (fake)" >&2; exit 1; }
exit 0
FAKE
for n in verify-data legacy-sql cdc-lag migrate-stop site-check; do cp "$work/bin/step" "$work/bin/$n"; done

# docker (loadtest): logs its args, writes the summary k6 would into the mounted results dir.
cat > "$work/bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STATE/docker.args"
dir=$(sed -n 's/^\(.*\):\/results$/\1/p' "$STATE/docker.args")
cp "$STATE/k6-summary.json" "$dir/$(sed -n 's/^\/results\/\(k6-.*\.json\)$/\1/p' "$STATE/docker.args")"
exit "$(cat "$STATE/k6-exit" 2>/dev/null || echo 0)"
FAKE
# node (edit-check): logs the env edit-check.js reads, answers as it would.
cat > "$work/bin/node" <<'FAKE'
#!/usr/bin/env bash
echo "node $* URL=$WIKI_URL USER=$WIKI_ADMIN_EMAIL PASS=$WIKI_ADMIN_PASSWORD MODE=$MODE MARKER=$MARKER EXPECT=$EXPECT" >> "$STATE/calls.log"
[ -f "$STATE/fail.node" ] && { echo "edit-check: GET /healthz answered by caddy, not cloudfront" >&2; exit 1; }
echo "{\"mode\": \"$MODE\", \"marker\": \"$MARKER\", \"backend\": \"$EXPECT\"}"
FAKE
chmod +x "$work"/bin/*
echo "# test roots" > "$work/roots.pem"
export CA_ROOTS="$work/roots.pem"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
reset() {
  rm -rf "$work/results" "$work"/fail.* "$work"/no-* "$work/batch.json" "$work/codes" "$work/backends"
  : > "$work/calls.log"; : > "$work/curl.log"
  echo "100 0" > "$work/weights"; echo running > "$work/status"; echo 2 > "$work/min_tasks"
  echo '[{"TableName": "pages", "ValidationState": "Validated", "ValidationFailedRecords": 0},
         {"TableName": "users", "ValidationState": "Validated", "ValidationFailedRecords": 0}]' > "$work/tables"
  echo "sessions_ended=1" > "$work/out.legacy-sql"
  printf 'cdc-lag: page 1 on RDS\ncdc-lag: CDC lag: 1.06s\n' > "$work/out.cdc-lag"
}
target() {
  VERIFY_DATA="$work/bin/verify-data" LEGACY_SQL="$work/bin/legacy-sql" CDC_LAG="$work/bin/cdc-lag" \
  MIGRATE_STOP="$work/bin/migrate-stop" SITE_CHECK="$work/bin/site-check" CURL="$work/bin/curl" \
    make -s -C "$repo" "$@" TF="$work/bin/terraform" AWS="$work/bin/aws" RESULTS="$work/results" 2>&1
}
calls() { cat "$work/calls.log"; }
events() { awk '{print $2}' "$work/results/timeline.log" | tr '\n' ' '; }
# called_before <pattern a> <pattern b>: the first call matching a comes before the first matching b.
called_before() { local a b; a=$(grep -n -m1 -- "$1" "$work/calls.log" | cut -d: -f1); b=$(grep -n -m1 -- "$2" "$work/calls.log" | cut -d: -f1)
                  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }

# --- lib.sh backend -----------------------------------------------------------------------------

# shellcheck source=scripts/lib.sh
. "$repo/scripts/lib.sh"
[ "$(printf 'HTTP/2 200\nVia: 1.1 x.cloudfront.net (CloudFront)\n' | backend)" = cloudfront ] || fail "Via (CloudFront)"
[ "$(printf 'HTTP/2 502\nX-Amz-Cf-Id: abc==\n' | backend)" = cloudfront ] || fail "X-Amz-Cf-Id alone"
[ "$(printf 'HTTP/2 200\nvia: 1.1 Caddy\n' | backend)" = caddy ] || fail "Via: 1.1 Caddy (what Caddy 2.11 sends)"
[ "$(printf 'HTTP/1.1 200 OK\nServer: Caddy\n' | backend)" = caddy ] || fail "Server: Caddy"
[ "$(printf 'HTTP/1.1 200 OK\nX-Powered-By: Express\n' | backend)" = other ] || fail "neither"
pass "backend: CloudFront by Via or X-Amz-Cf-Id, legacy by Via or Server naming Caddy, else other"

# --- dns-weights ----------------------------------------------------------------------------------

# 1. show reads only wiki.<domain>'s two weighted A records.
reset
out=$(target dns-weights) || fail "dns-weights: $out"
[ "$out" = "legacy=100 aws=0" ] || fail "show: $out"
grep -q "list-resource-record-sets .*--hosted-zone-id Z0HOSTEDZONE .*--start-record-name wiki.example.dev --start-record-type A" "$work/calls.log" || fail "list call: $(calls)"
pass "dns-weights show: legacy=100 aws=0, other records ignored"

# 2. set flips both records in one batch, each as Route 53 listed it but for the weight.
reset
out=$(TF="$work/bin/terraform" AWS="$work/bin/aws" "$repo/scripts/dns-weights.sh" set 0 100) || fail "set: $out"
[ "$(grep -c 'change-resource-record-sets' "$work/calls.log")" = 1 ] || fail "one change batch: $(calls)"
python3 - "$work/batch.json" <<'PY' || fail "batch: $(cat "$work/batch.json")"
import json, sys
c = json.load(open(sys.argv[1]))["Changes"]
assert [x["Action"] for x in c] == ["UPSERT", "UPSERT"], c
r = {x["ResourceRecordSet"]["SetIdentifier"]: x["ResourceRecordSet"] for x in c}
assert r["legacy"] == {"Name": "wiki.example.dev.", "Type": "A", "SetIdentifier": "legacy", "Weight": 0, "TTL": 60,
                       "ResourceRecords": [{"Value": "198.51.100.7"}]}, r["legacy"]
assert r["aws"] == {"Name": "wiki.example.dev.", "Type": "A", "SetIdentifier": "aws", "Weight": 100,
                    "AliasTarget": {"HostedZoneId": "Z2FDTNDATAQYW2", "DNSName": "d111.cloudfront.net.", "EvaluateTargetHealth": False}}, r["aws"]
PY
grep -q "route53 wait resource-record-sets-changed .*--id /change/C0FLIP" "$work/calls.log" || fail "no INSYNC wait: $(calls)"
grep -q "INSYNC at" <<<"$out" || fail "no INSYNC time: $out"
pass "dns-weights set: one batch of two UPSERTs, only the weights changed, waited to INSYNC"

# 3. Nothing to do when the weights already match; 4. a missing record is named.
reset
out=$(TF="$work/bin/terraform" AWS="$work/bin/aws" "$repo/scripts/dns-weights.sh" set 100 0) || fail "set (no-op): $out"
! grep -q change-resource-record-sets "$work/calls.log" || fail "changed weights that already matched"
grep -q "already legacy=100 aws=0" <<<"$out" || fail "no-op message: $out"
reset; touch "$work/no-aws-record"
out=$(target dns-weights) && fail "dns-weights passed without the aws record"
grep -q "no weighted A record aws" <<<"$out" || fail "missing record not named: $out"
pass "dns-weights: no-op when already set; names a missing record"

# --- cutover ----------------------------------------------------------------------------------------

# 5. The whole cutover, in ADR-002 order, stamped into the timeline.
reset
out=$(target cutover) || fail "cutover: $out"
called_before "^verify-data" "^cdc-lag" || fail "froze or drained before verify-data: $(calls)"
grep -q "^cdc-lag .*BEFORE_EDIT=.*scripts/legacy-freeze.sh$" "$work/calls.log" || fail "the freeze must run as cdc-lag's BEFORE_EDIT: $(calls)"
called_before "^cdc-lag" "^legacy-sql .*scripts/legacy-freeze.sql" || fail "freeze SQL not run by the hook: $(calls)"
called_before "^legacy-sql .*legacy-freeze.sql" "^migrate-stop" || fail "stopped CDC before the freeze"
called_before "^cdc-lag" "^migrate-stop" || fail "stopped CDC before the drain"
called_before "^migrate-stop" "^site-check" || fail "checked the target before migrate-stop"
called_before "^site-check" "change-resource-record-sets" || fail "flipped before the target check"
grep -q "^site-check  EXPECT=cloudfront VIA=d111.cloudfront.net SITE_HOST=wiki.example.dev " "$work/calls.log" || fail "site-check env: $(calls)"
grep -q -- "--connect-to ::d111.cloudfront.net https://wiki.example.dev/healthz" "$work/curl.log" || fail "healthz via CloudFront: $(cat "$work/curl.log")"
[ "$(cat "$work/weights")" = "0 100" ] || fail "weights: $(cat "$work/weights")"
[ "$(events)" = "cutover_start freeze_requested frozen drained target_ready target_checked flip_requested flip_insync cutover_done " ] || fail "timeline: $(events)"
grep -q " frozen sessions_ended=1$" "$work/results/timeline.log" || fail "frozen detail"
grep -q " drained CDC lag: 1.06s$" "$work/results/timeline.log" || fail "drained detail: $(cat "$work/results/timeline.log")"
grep -q "gate ok: DMS task running, 2/2 tables Validated" <<<"$out" || fail "validation gate: $out"
! grep -q "warning: min_tasks" <<<"$out" || fail "warned at min_tasks 2"
pass "cutover: gates, freeze, drain, migrate-stop, CloudFront check, flip, in order and stamped"

# 6. Refuses when DNS isn't on legacy; 7. when validation isn't clean; 8. when CDC isn't running.
reset; echo "0 100" > "$work/weights"
out=$(target cutover) && fail "cutover ran with DNS already flipped"
grep -q "public DNS is 'legacy=0 aws=100'" <<<"$out" || fail "DNS gate message: $out"
! grep -q "^legacy-sql" "$work/calls.log" || fail "froze despite the DNS gate"
reset
echo '[{"TableName": "pages", "ValidationState": "Pending records", "ValidationFailedRecords": 0},
       {"TableName": "users", "ValidationState": "Validated", "ValidationFailedRecords": 2}]' > "$work/tables"
out=$(target cutover) && fail "cutover ran with validation pending"
grep -q "1/2 tables Validated, 2 failed records; not Validated: pages (Pending records)" <<<"$out" || fail "validation message: $out"
grep -q "stopped at the gates; nothing was changed" <<<"$out" || fail "gates message: $out"
! grep -q "^legacy-sql\|^verify-data" "$work/calls.log" || fail "went past the validation gate: $(calls)"
reset; echo stopped > "$work/status"
out=$(target cutover) && fail "cutover ran with the task stopped"
grep -q "the DMS task is 'stopped', not running" <<<"$out" || fail "task gate message: $out"
pass "cutover gates: DNS on legacy, CDC running, validation clean, before anything changes"

# 9. A failed drain leaves DNS alone, says how to recover, and stamps the abort.
reset; touch "$work/fail.cdc-lag"
out=$(target cutover) && fail "cutover passed a failed drain"
! grep -q "^migrate-stop" "$work/calls.log" || fail "migrate-stop after a failed drain"
! grep -q change-resource-record-sets "$work/calls.log" || fail "flipped after a failed drain"
grep -q "Legacy may be read-only; CDC still runs" <<<"$out" && grep -q "'make rollback' to unfreeze" <<<"$out" || fail "drain abort message: $out"
grep -q " aborted drain$" "$work/results/timeline.log" || fail "abort not stamped"
pass "cutover: a failed drain stops before migrate-stop and the flip, with recovery steps"

# 9b. A failed freeze fails the drain step before the marker; FROM=drain doesn't freeze again.
reset; touch "$work/fail.legacy-sql"
out=$(target cutover) && fail "cutover passed a failed freeze"
! grep -q "^migrate-stop" "$work/calls.log" || fail "migrate-stop after a failed freeze"
[ "$(events)" = "cutover_start freeze_requested aborted " ] || fail "failed-freeze timeline: $(events)"
reset
out=$(target cutover FROM=drain) || fail "cutover FROM=drain: $out"
grep -q "^cdc-lag .*BEFORE_EDIT=$" "$work/calls.log" && ! grep -q "^legacy-sql" "$work/calls.log" || fail "FROM=drain froze again: $(calls)"
pass "cutover: a failed freeze stops the cutover; FROM=drain drains without freezing again"

# 10. A failed target check leaves DNS alone; FROM=check resumes there, skipping the rest.
reset; touch "$work/fail.site-check"
out=$(target cutover) && fail "cutover passed a failed target check"
! grep -q change-resource-record-sets "$work/calls.log" || fail "flipped after a failed check"
grep -q "make cutover FROM=check" <<<"$out" || fail "check abort message: $out"
rm "$work/fail.site-check"; : > "$work/calls.log"
out=$(target cutover FROM=check) || fail "cutover FROM=check: $out"
! grep -q "^verify-data\|^legacy-sql\|^cdc-lag\|^migrate-stop\|describe-table-statistics" "$work/calls.log" || fail "FROM=check ran earlier steps: $(calls)"
grep -q "^site-check" "$work/calls.log" && [ "$(cat "$work/weights")" = "0 100" ] || fail "FROM=check did not check and flip: $(calls)"
out=$(target cutover FROM=nope) && fail "accepted FROM=nope"
grep -q "FROM must be one of: gates freeze drain finish check flip" <<<"$out" || fail "FROM message: $out"
pass "cutover: a failed target check stops before the flip; FROM=check resumes there"

# 11. The target must answer /healthz through CloudFront before the check; min_tasks 1 warns.
reset; printf '503\n503\n200\n' > "$work/codes"; echo 1 > "$work/min_tasks"
out=$(target cutover) || fail "cutover (target warming up): $out"
[ "$(grep -c healthz "$work/curl.log")" = 3 ] || fail "healthz polls: $(cat "$work/curl.log")"
grep -q "warning: min_tasks is 1; the rehearsal runs 2" <<<"$out" || fail "min_tasks warning: $out"
reset; echo 503 > "$work/codes"
out=$(TARGET_TIMEOUT=0 target cutover) && fail "cutover passed with the target down"
grep -q "healthz via d111.cloudfront.net not 200 after 0s" <<<"$out" || fail "healthz timeout message: $out"
! grep -q change-resource-record-sets "$work/calls.log" || fail "flipped with the target down"
pass "cutover: waits for /healthz through CloudFront; warns below 2 tasks"

# --- rollback ----------------------------------------------------------------------------------------

# 12. After a cutover: flip back first, then unfreeze, and log the data-loss window.
reset
target cutover >/dev/null || fail "cutover before rollback"
: > "$work/calls.log"
out=$(target rollback) || fail "rollback: $out"
[ "$(cat "$work/weights")" = "100 0" ] || fail "rollback weights: $(cat "$work/weights")"
called_before "change-resource-record-sets" "^legacy-sql .*legacy-unfreeze.sql" || fail "unfroze before the flip: $(calls)"
tl=$(events)
[ "${tl#*cutover_done }" = "rollback_requested rollback_insync unfrozen loss_window " ] || fail "rollback timeline: $tl"
python3 - "$work/results/timeline.log" <<'PY' || fail "loss window: $(cat "$work/results/timeline.log")"
import sys
from datetime import datetime, timedelta
ev = {l.split()[1]: l.split() for l in open(sys.argv[1])}
t = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
w = ev["loss_window"]
assert w[2] == ev["flip_requested"][0], w
assert t(w[3]) == t(ev["rollback_insync"][0]) + timedelta(seconds=60), w
assert abs((t(w[3]) - t(w[2])).total_seconds() - float(w[4].rstrip("s"))) < 0.05, w
PY
grep -q "data-loss window: writes made on the target from .* are not on legacy" <<<"$out" || fail "loss message: $out"
pass "rollback: flip back, then unfreeze; data-loss window = cutover flip .. rollback INSYNC + TTL"

# 13. A rollback after an aborted cutover (no flip): no batch, unfreeze, nothing lost; and a
#     second rollback doesn't count the first cutover's flip again.
reset; touch "$work/fail.cdc-lag"
target cutover >/dev/null && fail "cutover should abort"
rm "$work/fail.cdc-lag"; : > "$work/calls.log"
out=$(target rollback) || fail "rollback (aborted cutover): $out"
! grep -q change-resource-record-sets "$work/calls.log" || fail "flipped DNS that never moved"
grep -q "^legacy-sql .*legacy-unfreeze.sql" "$work/calls.log" || fail "no unfreeze: $(calls)"
grep -q "no writes are lost" <<<"$out" || fail "no-loss message: $out"
reset
target cutover >/dev/null && target rollback >/dev/null || fail "cutover + rollback"
out=$(target rollback) || fail "second rollback: $out"
grep -q "no writes are lost" <<<"$out" || fail "second rollback counted the old flip: $out"
pass "rollback: after an aborted cutover, and twice in a row, nothing to flip and nothing lost"

# --- probe ---------------------------------------------------------------------------------------------

# probe_log <file> <seconds after 00:00:00>:<code>:<backend>...
probe_log() { local f=$1; shift; : > "$f"; for s in "$@"; do IFS=: read -r sec code who <<<"$s"
  printf '2026-12-10T00:%02d:%02d.000Z %s %s 192.0.2.10 0.05\n' $((sec / 60)) $((sec % 60)) "$code" "$who" >> "$f"; done; }
summary() { "$repo/scripts/probe.sh" summary "$@" 2>&1; }

# 14. Freeze at 0:10, two failed requests, the target for good from 1:40 (after one flap).
probe_log "$work/p.log" 0:200:caddy 10:200:caddy 20:000:none 21:502:caddy 22:200:caddy 90:200:cloudfront 91:200:caddy 100:200:cloudfront 101:200:cloudfront
printf '2026-12-10T00:00:10.000Z freeze_requested\n2026-12-10T00:01:20.000Z flip_requested\n' > "$work/t.log"
out=$(summary "$work/p.log" "$work/t.log") || fail "probe summary: $out"
grep -q "read downtime 2.0s (1 outage(s), longest 2.0s)" <<<"$out" || fail "read downtime: $out"
grep -q "answers: caddy 4, cloudfront 3, failed 2" <<<"$out" || fail "answer counts: $out"
grep -q "backend change at 00:01:30.000Z: caddy -> cloudfront" <<<"$out" && grep -q "00:01:31.000Z: cloudfront -> caddy" <<<"$out" || fail "changes: $out"
grep -q "target answering for good from 00:01:40.000Z" <<<"$out" || fail "for good: $out"
grep -q "write window 90.0s (limit 300s): PASS" <<<"$out" || fail "write window: $out"
out=$(LIMIT=60 summary "$work/p.log" "$work/t.log") && fail "summary passed a window over the limit"
grep -q "write window 90.0s (limit 60s): FAIL" <<<"$out" || fail "FAIL verdict: $out"
pass "probe summary: read downtime, backend changes, write window from the freeze, PASS/FAIL"

# 15. With a rollback: legacy back for good, and this client's data-loss window.
probe_log "$work/p.log" 0:200:caddy 30:200:cloudfront 40:200:cloudfront 200:200:cloudfront 230:200:caddy 240:200:caddy
printf '2026-12-10T00:00:10.000Z freeze_requested\n2026-12-10T00:03:00.000Z rollback_requested\n' > "$work/t.log"
out=$(summary "$work/p.log" "$work/t.log") || fail "probe summary (rollback): $out"
grep -q "write window 20.0s" <<<"$out" || fail "write window (rollback): $out"
grep -q "rollback at 00:03:00.000Z, legacy answering for good from 00:03:50.000Z (50.0s)" <<<"$out" || fail "rollback line: $out"
grep -q "data-loss window (this client): 00:00:30.000Z .. 00:03:20.000Z, 170.0s" <<<"$out" || fail "loss line: $out"
pass "probe summary: rollback back to legacy, and this client's data-loss window"

# 16. Without a timeline, or still down at the end: no write window; the outage runs to the end.
probe_log "$work/p.log" 0:200:caddy 1:000:none 5:000:none
out=$(summary "$work/p.log") || fail "probe summary (no timeline): $out"
grep -q "read downtime 4.0s" <<<"$out" && grep -q "still down at the end of the log" <<<"$out" || fail "open outage: $out"
! grep -q "write window" <<<"$out" || fail "write window without a timeline: $out"
pass "probe summary: no timeline, no write window; an outage open at the end counts to the end"

# 17. probe run: one line per request, with who answered; then the summary.
reset; printf '200\n000\n200\n' > "$work/codes"; printf 'caddy\nnone\ncloudfront\n' > "$work/backends"
out=$(SITE_HOST=wiki.example.dev CURL="$work/bin/curl" COUNT=3 "$repo/scripts/probe.sh" run "$work/results/probe.log") || fail "probe run: $out"
[ "$(awk '{print $2, $3}' "$work/results/probe.log" | tr '\n' ' ')" = "200 caddy 000 none 200 cloudfront " ] || fail "probe log: $(cat "$work/results/probe.log")"
grep -q -- "--cacert .* --max-time 2 .* https://wiki.example.dev/$" "$work/curl.log" || fail "probe curl: $(cat "$work/curl.log")"
grep -q "probe: 3 requests" <<<"$out" || fail "no summary after run: $out"
pass "probe run: logs status and backend per request (000/none when no answer), then summarizes"

# --- site-check ------------------------------------------------------------------------------------------

# A seed fixture: three pages, one with a path Wiki.js would read as locale `it`, and an asset.
mkdir -p "$work/seed/pages/a" "$work/seed/assets"
printf -- '---\ntitle: Home\npath: home\n---\nBody\n' > "$work/seed/pages/home.md"
printf -- '---\ntitle: X\npath: it/runbooks/x\n---\npath: not/front-matter\n' > "$work/seed/pages/a/x.md"
printf -- '---\ntitle: Y\npath: clinical/sops/y\n---\nBody\n' > "$work/seed/pages/a/y.md"
: > "$work/seed/assets/logo.png"
export SEED_DIR="$work/seed"
[ "$(seed_paths "$SEED_DIR" | tr '\n' ' ')" = "/ /clinical/sops/y /en/it/runbooks/x /home /logo.png " ] || fail "seed_paths: $(seed_paths "$SEED_DIR")"
pass "seed_paths: /, each page by its front-matter path (explicit locale when Wiki.js would read one), each asset"

# 18. Every seed path through VIA.
reset
out=$(EXPECT=cloudfront SITE_HOST=wiki.example.dev VIA=d111.cloudfront.net CURL="$work/bin/curl" "$repo/scripts/site-check.sh") || fail "site-check: $out"
[ "$(wc -l < "$work/curl.log" | tr -d ' ')" = 5 ] || fail "requests: $(cat "$work/curl.log")"
grep -q -- "--connect-to ::d111.cloudfront.net .*https://wiki.example.dev/en/it/runbooks/x$" "$work/curl.log" || fail "locale-like path: $(cat "$work/curl.log")"
grep -q "https://wiki.example.dev/logo.png$" "$work/curl.log" && grep -q "https://wiki.example.dev/$" "$work/curl.log" || fail "logo or /"
grep -q "all 5 seed paths .* answered 200 from cloudfront" <<<"$out" || fail "site-check message: $out"
# 19. The wrong backend, or a 404, fails and names the path.
reset; echo caddy > "$work/backends"
out=$(EXPECT=cloudfront SITE_HOST=wiki.example.dev CURL="$work/bin/curl" "$repo/scripts/site-check.sh" 2>&1) && fail "site-check passed answers from caddy"
grep -q "FAIL /: 200 from caddy (want 200 from cloudfront)" <<<"$out" || fail "wrong backend message: $out"
reset; printf '200\n404\n200\n' > "$work/codes"
out=$(EXPECT=any SITE_HOST=wiki.example.dev CURL="$work/bin/curl" "$repo/scripts/site-check.sh" 2>&1) && fail "site-check passed a 404"
grep -q "1 of 5 failed" <<<"$out" || fail "404 count: $out"
pass "site-check: every seed page and asset, 200 from the expected backend, else named"

# --- edit-check -----------------------------------------------------------------------------------------

# 19b. save logs in with legacy's admin secret through public DNS and stamps the marker;
#      absent checks the last saved marker; a failed check fails and stamps nothing.
reset
out=$(target edit-check MODE=save EXPECT=cloudfront DOMAIN=example.dev NODE="$work/bin/node") || fail "edit-check save: $out"
grep -q "^node .*scripts/edit-check.js URL=https://wiki.example.dev USER=admin@techhealth.example PASS=fake-pw-123 MODE=save MARKER=[0-9]*t[0-9]*z-[0-9]* EXPECT=cloudfront$" "$work/calls.log" || fail "save call: $(calls)"
! grep -q fake-pw-123 <<<"$out" || fail "printed the password: $out"
marker=$(awk '$2 == "test_edit_saved" {print $3}' "$work/results/timeline.log")
[ -n "$marker" ] && grep -q " test_edit_saved $marker cloudfront$" "$work/results/timeline.log" || fail "saved stamp: $(cat "$work/results/timeline.log")"
out=$(target edit-check MODE=absent EXPECT=caddy DOMAIN=example.dev NODE="$work/bin/node") || fail "edit-check absent: $out"
grep -q "MODE=absent MARKER=$marker EXPECT=caddy$" "$work/calls.log" || fail "absent did not check the saved marker: $(calls)"
grep -q " test_edit_absent $marker caddy$" "$work/results/timeline.log" || fail "absent stamp"
touch "$work/fail.node"
out=$(target edit-check MODE=save EXPECT=cloudfront DOMAIN=example.dev NODE="$work/bin/node") && fail "edit-check passed a failed save"
[ "$(grep -c test_edit "$work/results/timeline.log")" = 2 ] || fail "stamped a failed save"
rm -f "$work/fail.node"
pass "edit-check: admin save through public DNS, stamped; absent checks the saved marker; failures stamp nothing"

# --- loadtest ----------------------------------------------------------------------------------------------

# 20. k6 in the pinned image, against the site, expecting the label's backend; prints the numbers.
reset; rm -f "$work/k6-exit"
echo '{"metrics": {"http_reqs": {"count": 360}, "http_req_duration": {"med": 40.1, "p(95)": 81.25, "p(99)": 120.5},
       "http_req_failed": {"value": 0.0028}, "checks": {"passes": 719, "fails": 1}}}' > "$work/k6-summary.json"
out=$(target loadtest LABEL=legacy DOCKER="$work/bin/docker" DOMAIN=example.dev) || fail "loadtest: $out"
grep -qx "grafana/k6:2.4.0@sha256:d41bb79cd8de5a7ad619b53570e3712633e8bff0937010a5c6c57a4747e7a276" "$work/docker.args" || fail "image: $(cat "$work/docker.args")"
grep -qx "EXPECT=caddy" "$work/docker.args" && grep -qx "BASE_URL=https://wiki.example.dev" "$work/docker.args" || fail "env: $(cat "$work/docker.args")"
grep -qx "URLS=/,/clinical/sops/y,/en/it/runbooks/x,/home,/logo.png" "$work/docker.args" || fail "URLS: $(grep URLS "$work/docker.args")"
grep -qx "$repo/seed/letsencrypt-staging-roots.pem:/staging-roots/le-staging.pem:ro" "$work/docker.args" || fail "staging roots from the repo's seed/"
grep -qx "SSL_CERT_DIR=/staging-roots" "$work/docker.args" && grep -q "letsencrypt-staging-roots.pem:/staging-roots/le-staging.pem:ro" "$work/docker.args" || fail "staging roots"
[ -f "$work/results/k6-legacy.json" ] || fail "no k6-legacy.json"
grep -q "legacy: 360 requests, p95 81.2 ms (median 40.1, p99 120.5), errors 0.28%, checks 719/720" <<<"$out" || fail "numbers: $out"
echo 99 > "$work/k6-exit"
out=$(target loadtest LABEL=target DOCKER="$work/bin/docker" DOMAIN=example.dev) && fail "loadtest passed a failed threshold"
grep -qx "EXPECT=cloudfront" "$work/docker.args" || fail "target expects cloudfront"
grep -q "target: 360 requests" <<<"$out" && grep -q "k6 exited 99" <<<"$out" || fail "threshold failure: $out"
pass "loadtest: pinned k6, label's backend, seed URLs, staging roots; summary kept, threshold failures fail"
rm -f "$work/k6-exit"

echo "all cutover script tests passed"
