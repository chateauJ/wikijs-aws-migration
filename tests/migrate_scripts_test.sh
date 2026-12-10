#!/usr/bin/env bash
# Tests for the Issue #9 scripts behind `make migrate-start | migrate-status | migrate-stop |
# verify-data | cdc-lag` (and scripts/legacy-sql.sh, scripts/run-task.sh), with fake
# terraform and aws binaries, so they make no AWS calls. The fakes log every call; the
# scenario lives in files under $STATE.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/migrate-scripts-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
export STATE="$work"

cat > "$work/terraform" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  *"output -raw replication_task_arn") echo arn:aws:dms:us-west-2:111122223333:task:TASKRESID ;;
  *"output -raw replication_instance_arn") echo arn:aws:dms:us-west-2:111122223333:rep:INSTRESID ;;
  *"output -raw replication_instance_id") echo wikijs ;;
  *"output -raw task_log_group") echo dms-tasks-wikijs ;;
  *"output -json endpoint_arns") echo '{"source": "arn:src", "target": "arn:tgt"}' ;;
  *"output -json service") echo '{"cluster": "wikijs", "service": "wikijs", "target_group_arn": "arn:tg"}' ;;
  *"output -raw min_tasks") echo 2 ;;
  *"output -raw instance_id") [ -f "$STATE/no-legacy" ] && exit 1; echo i-0legacy ;;
  *"output -json migrate_task")
    echo '{"cluster": "wikijs", "task_definition": "arn:aws:ecs:us-west-2:111122223333:task-definition/wikijs-migrate:1",
           "container": "migrate", "subnets": ["subnet-a", "subnet-b"], "security_groups": ["sg-app"],
           "log_group": "/ecs/wikijs-migrate", "log_prefix": "migrate"}' ;;
  *) echo "unexpected terraform $*" >&2; exit 1 ;;
esac
FAKE

# next <file>: the next line of $STATE/<file> per call (the last line repeats).
cat > "$work/aws" <<'FAKE'
#!/usr/bin/env bash
echo "aws $*" >> "$STATE/calls.log"
next() { n=$(( $(cat "$STATE/$1.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STATE/$1.n"
         line=$(sed -n "${n}p" "$STATE/$1"); [ -n "$line" ] || line=$(tail -1 "$STATE/$1"); echo "$line"; }
case "$1 $2" in
  "ecs run-task")
    sed -n 's/.*"name": "MODE", "value": "\([a-z]*\)".*/\1/p' <<<"$*" > "$STATE/mode"
    echo '{"tasks": [{"taskArn": "arn:aws:ecs:us-west-2:111122223333:task/wikijs/t1"}], "failures": []}' ;;
  "ecs describe-tasks")
    echo "{\"tasks\": [{\"stoppedReason\": \"Essential container in task exited\", \"containers\": [{\"name\": \"migrate\", \"exitCode\": $(cat "$STATE/exit.$(cat "$STATE/mode")" 2>/dev/null || echo 0)}]}]}" ;;
  "logs get-log-events") cat "$STATE/log.$(cat "$STATE/mode")" 2>/dev/null || true ;;
  "ecs update-service") echo 0 ;;
  "dms describe-replication-tasks")
    if [[ "$*" == *"ReplicationTasks[0].Status"* ]]; then cat "$STATE/status"; else next tasks; fi ;;
  "dms describe-connections") echo "{\"Status\": \"$(cat "$STATE/conn")\", \"LastFailureMessage\": \"timeout connecting to 10.10.1.5:5432\"}" ;;
  "ssm send-command") echo cmd-1 ;;
  "ssm get-command-invocation") next ssm ;;
  "dms describe-table-statistics") if [ -f "$STATE/tablestats" ]; then next tablestats; else cat "$STATE/tables"; fi ;;
  "cloudwatch list-metrics") cat "$STATE/metrics" ;;
  "cloudwatch get-metric-statistics")
    case "$*" in *CDCLatencySource*) echo '{"Datapoints": [{"Timestamp": "2026-12-09T10:00:00Z", "Maximum": 1.0}, {"Timestamp": "2026-12-09T10:01:00Z", "Maximum": 2.0}]}' ;;
                 *) echo '{"Datapoints": [{"Timestamp": "2026-12-09T10:01:00Z", "Maximum": 3.0}]}' ;; esac ;;
  "ecs describe-services") echo '{"desiredCount": 0, "runningCount": 0}' ;;
  "application-autoscaling register-scalable-target"|"ecs wait"|"dms stop-replication-task"|"dms wait"|\
  "dms test-connection"|"dms start-replication-task"|"ecs stop-task") ;;
  *) echo "unexpected aws $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$work/terraform" "$work/aws"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
reset() { rm -f "$work"/*.n "$work"/log.* "$work"/exit.* "$work/no-legacy" "$work/tablestats"; : > "$work/calls.log"; echo ready > "$work/status"; echo successful > "$work/conn"; }
target() { make -s -C "$repo" "$1" TF="$work/terraform" AWS="$work/aws" 2>&1; }
calls() { cat "$work/calls.log"; }
# called_before <pattern a> <pattern b>: the first call matching a comes before the first matching b.
called_before() { local a b; a=$(grep -n -m1 -- "$1" "$work/calls.log" | cut -d: -f1); b=$(grep -n -m1 -- "$2" "$work/calls.log" | cut -d: -f1)
                  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
# task_json <status> [ReplicationTaskStartDate] [stale]: one describe-replication-tasks answer;
# "stale" adds the task statistics DMS left from an earlier load (100%, its times).
stale_stats=', "ReplicationTaskStats": {"FullLoadProgressPercent": 100, "TablesLoaded": 3, "TablesLoading": 0, "TablesQueued": 0, "TablesErrored": 0, "FullLoadStartDate": "2026-12-09T09:00:05Z", "FullLoadFinishDate": "2026-12-09T09:00:28.22Z"}'
task_json() {
  local stats=""; [ -z "${3:-}" ] || stats=$stale_stats
  printf '{"ReplicationTaskIdentifier": "wikijs-migrate", "Status": "%s"%s%s}\n' "$1" \
    "${2:+, \"ReplicationTaskStartDate\": \"$2\"}" "$stats"
}
# tbl <table> <state> [load start] [load end]: one table's statistics.
tbl() { printf '{"TableName": "%s", "TableState": "%s"%s%s}' "$1" "$2" "${3:+, \"FullLoadStartTime\": \"$3\"}" "${4:+, \"FullLoadEndTime\": \"$4\"}"; }
# tables <tbl>...: one describe-table-statistics answer, on one line.
tables() { local IFS=,; echo "[$*]"; }
export INTERVAL=0

# --- migrate-start -------------------------------------------------------------

# 1. First run: park, prepare, test both endpoints, start-replication, wait for the load.
reset
t0=2026-12-09T10:00:00.000000-08:00
{ task_json ready; task_json starting; task_json running $t0; task_json running $t0; } > "$work/tasks"
{ tables "$(tbl analytics "Table completed" 2026-12-09T10:00:01-08:00 2026-12-09T10:00:02-08:00)" \
         "$(tbl pages "Full load" 2026-12-09T10:00:02-08:00)" "$(tbl users "Before load")"
  tables "$(tbl analytics "Table completed" 2026-12-09T10:00:01-08:00 2026-12-09T10:00:02-08:00)" \
         "$(tbl pages "Table completed" 2026-12-09T10:00:02-08:00 2026-12-09T10:01:00-08:00)" \
         "$(tbl users "Table completed" 2026-12-09T10:00:30-08:00 2026-12-09T10:01:06.5-08:00)"; } > "$work/tablestats"
echo '{"mode":"prepare","tables_emptied":30,"lob_columns_relaxed":16,"dms_fk_checks_off":true}' > "$work/log.prepare"
out=$(target migrate-start) || fail "migrate-start: $out"
grep -q "register-scalable-target .*--resource-id service/wikijs/wikijs .*--min-capacity 0" "$work/calls.log" || fail "not parked: $(calls)"
grep -q "ecs update-service .*--desired-count 0" "$work/calls.log" || fail "desired not 0"
called_before "ecs wait services-stable" "ecs run-task" || fail "prepare ran before Wiki.js was parked: $(calls)"
grep -q 'ecs run-task .*wikijs-migrate:1 .*"name": "MODE", "value": "prepare"' "$work/calls.log" || fail "prepare task: $(calls)"
grep -q "awsvpcConfiguration={subnets=\[subnet-a,subnet-b\],securityGroups=\[sg-app\],assignPublicIp=DISABLED}" "$work/calls.log" || fail "task network"
called_before "MODE.*prepare" "dms test-connection" || fail "endpoints tested before the dms login exists"
[ "$(grep -c "dms test-connection" "$work/calls.log")" = 2 ] || fail "both endpoints must be tested"
called_before "dms test-connection .*arn:tgt" "dms start-replication-task" || fail "started before the connection tests"
grep -q "dms start-replication-task .*--start-replication-task-type start-replication" "$work/calls.log" || fail "first start type: $(calls)"
! grep -q "stop-replication-task" "$work/calls.log" || fail "stopped a task that was ready"
grep -q "starting: waiting for DMS to record this start" <<<"$out" || fail "no start wait: $out"
grep -q "running: full load, 1 of 3 tables loaded" <<<"$out" || fail "no progress: $out"
grep -q "full load done: 3 tables in 65.50s" <<<"$out" || fail "no load time: $out"
grep -q '"tables_emptied":30' <<<"$out" || fail "prepare result not shown: $out"
pass "migrate-start: parks Wiki.js, prepares RDS, tests both endpoints, starts, waits for every table"

# 2. A running task is stopped before prepare empties the tables; the restart reloads.
reset; echo prepare > "$work/mode"
{ task_json running 2026-12-09T09:00:00Z; task_json running 2026-12-09T10:00:00Z; } > "$work/tasks"
tables "$(tbl pages "Table completed" 2026-12-09T10:00:01Z 2026-12-09T10:00:30Z)" > "$work/tablestats"
out=$(target migrate-start) || fail "migrate-start (running): $out"
called_before "dms stop-replication-task" "ecs run-task" || fail "prepare ran while the task was running: $(calls)"
grep -q "dms wait replication-task-stopped" "$work/calls.log" || fail "did not wait for the stop"
grep -q "start-replication-task-type reload-target" "$work/calls.log" || fail "restart must reload-target: $(calls)"
pass "migrate-start: stops a running task first, then reload-target"

# 2b. After a reload DMS can keep the previous load's task statistics (100%, old times) and,
#     for a while, its start time and table rows (live run, #9): done only once every table
#     has completed a load that began after this start; the time comes from those loads.
reset
old=2026-12-09T09:00:00Z; new=2026-12-09T10:00:00Z
{ task_json stopped $old stale; task_json running $old stale; task_json running $new stale; } > "$work/tasks"
{ tables "$(tbl analytics "Table completed" 2026-12-09T09:00:05Z 2026-12-09T09:00:10Z)" \
         "$(tbl pages "Table completed" 2026-12-09T09:00:06Z 2026-12-09T09:00:20Z)" \
         "$(tbl users "Table completed" 2026-12-09T09:00:07Z 2026-12-09T09:00:28.22Z)"
  tables "$(tbl analytics "Table completed" 2026-12-09T10:00:10Z 2026-12-09T10:00:12Z)" \
         "$(tbl pages "Table completed" 2026-12-09T10:00:11Z 2026-12-09T10:00:30Z)" \
         "$(tbl users "Full load" 2026-12-09T10:00:31Z)"
  tables "$(tbl analytics "Table completed" 2026-12-09T10:00:10Z 2026-12-09T10:00:12Z)" \
         "$(tbl pages "Table completed" 2026-12-09T10:00:11Z 2026-12-09T10:00:30Z)" \
         "$(tbl users "Table completed" 2026-12-09T10:00:31Z 2026-12-09T10:00:40.5Z)"; } > "$work/tablestats"
out=$(target migrate-start) || fail "migrate-start (stale stats): $out"
grep -q "start-replication-task-type reload-target" "$work/calls.log" || fail "must reload-target: $(calls)"
grep -q "running: waiting for DMS to record this start" <<<"$out" || fail "trusted the previous start: $out"
grep -q "running: full load, 0 of 3 tables loaded" <<<"$out" || fail "counted the previous load's tables: $out"
grep -q "running: full load, 2 of 3 tables loaded" <<<"$out" || fail "no progress: $out"
grep -q "full load done: 3 tables in 30.50s" <<<"$out" || fail "load time must come from this load: $out"
pass "migrate-start: ignores the previous load's statistics after a reload"

# 3. A failing prepare stops everything before DMS is touched.
reset; task_json stopped > "$work/tasks"
echo 1 > "$work/exit.prepare"; echo 'migrate-task failed: no tables in schema public: start Wiki.js once' > "$work/log.prepare"
if out=$(target migrate-start); then fail "accepted a failed prepare"; fi
grep -q "start Wiki.js once" <<<"$out" || fail "prepare error not shown: $out"
! grep -q "dms test-connection\|start-replication-task" "$work/calls.log" || fail "went on after prepare failed"
pass "migrate-start: stops on a failed prepare, before testing or starting DMS"

# 4. An endpoint that can't connect stops it before the start, with DMS's message.
reset; task_json ready > "$work/tasks"; echo failed > "$work/conn"
if out=$(target migrate-start); then fail "accepted a failed connection"; fi
grep -q "source endpoint: connection failed: timeout connecting to 10.10.1.5:5432" <<<"$out" || fail "connection error: $out"
! grep -q "start-replication-task" "$work/calls.log" || fail "started despite a failed connection"
pass "migrate-start: a failed endpoint test stops it with DMS's message"

# 5. The task failing during the load fails the command with its reason.
reset
{ task_json ready; printf '%s\n' '{"Status": "failed", "StopReason": "Stop Reason FATAL_ERROR", "LastFailureMessage": "LOB truncated in pages.render"}'; } > "$work/tasks"
if out=$(target migrate-start); then fail "accepted a failed task"; fi
grep -q "the task failed: Stop Reason FATAL_ERROR LOB truncated in pages.render" <<<"$out" || fail "failure reason: $out"
grep -q "dms-tasks-wikijs" <<<"$out" || fail "should point at the task log group: $out"
pass "migrate-start: a failed load reports DMS's reason and the log group"

# 5b. A table in error fails it, naming the table.
reset
{ task_json ready; task_json running 2026-12-09T10:00:00Z; } > "$work/tasks"
tables "$(tbl analytics "Table completed" 2026-12-09T10:00:01Z 2026-12-09T10:00:02Z)" "$(tbl pages "Table error" 2026-12-09T10:00:02Z)" > "$work/tablestats"
if out=$(target migrate-start); then fail "accepted a table error"; fi
grep -q "table(s) errored: pages; see 'make migrate-status'" <<<"$out" || fail "table error: $out"
pass "migrate-start: a table in error fails it, naming the table"

# --- migrate-stop ----------------------------------------------------------------

# 6. Stop CDC, finalize RDS, then Wiki.js back at min_tasks.
reset; echo running > "$work/status"
echo '{"mode":"finalize","lob_columns_not_null":16,"sequences_synced":16,"dms_login":"disabled"}' > "$work/log.finalize"
out=$(target migrate-stop) || fail "migrate-stop: $out"
called_before "dms stop-replication-task" "ecs run-task" || fail "finalized before CDC stopped: $(calls)"
called_before "dms wait replication-task-stopped" "ecs run-task" || fail "did not wait for the stop"
grep -q '"name": "MODE", "value": "finalize"' "$work/calls.log" || fail "finalize task: $(calls)"
called_before "ecs run-task" "register-scalable-target" || fail "Wiki.js started before RDS was finished"
grep -q "register-scalable-target .*--min-capacity 2" "$work/calls.log" || fail "min not restored: $(calls)"
grep -q "ecs update-service .*--desired-count 2" "$work/calls.log" || fail "desired not restored"
grep -q "sequences_synced" <<<"$out" || fail "finalize result not shown: $out"
pass "migrate-stop: stops CDC, finalizes RDS, then restores Wiki.js to min_tasks"

# 7. A failed finalize leaves Wiki.js parked.
reset; echo stopped > "$work/status"; echo 1 > "$work/exit.finalize"
echo 'migrate-task failed: column "config" of relation "editors" contains null values' > "$work/log.finalize"
if out=$(target migrate-stop); then fail "accepted a failed finalize"; fi
! grep -q "register-scalable-target" "$work/calls.log" || fail "started Wiki.js on an unfinished RDS"
! grep -q "dms stop-replication-task" "$work/calls.log" || fail "stopped a task that was already stopped"
pass "migrate-stop: a failed finalize leaves Wiki.js parked"

# --- verify-data, legacy-sql --------------------------------------------------------

counts='[{"table": "pages", "rows": 3, "checksum": "aaa"}, {"table": "users", "rows": 2, "checksum": "bbb"}]'
ssm_ok() { python3 -c 'import json, sys; print(json.dumps({"Status": "Success", "StandardOutputContent": sys.argv[1] + "\n"}))' "$1"; }

# 8. Same counts and checksums on both sides: passes, prints the page count.
reset; { echo '{"Status": "InProgress"}'; ssm_ok "$counts"; } > "$work/ssm"
echo "{\"mode\":\"counts\",\"tables\":$counts}" > "$work/log.counts"
out=$(target verify-data) || fail "verify-data: $out"
grep -q "ssm send-command .*--instance-ids i-0legacy --document-name AWS-RunShellScript" "$work/calls.log" || fail "SSM call: $(calls)"
sql_b64=$(base64 < "$repo/scripts/table-counts.sql" | tr -d '\n')
grep -qF "echo $sql_b64 | base64 -d | docker compose exec -T db psql -U wikijs -d wiki" "$work/calls.log" || fail "legacy SQL not sent intact"
[ "$(grep -c "ssm get-command-invocation" "$work/calls.log")" = 2 ] || fail "should poll until Success"
grep -q "pages: legacy 3, RDS 3" <<<"$out" && grep -q "counts and checksums match" <<<"$out" || fail "verify output: $out"
pass "verify-data: runs table-counts.sql on legacy via SSM and on RDS via the task; match passes"

# 9. A row count or a checksum that differs fails, naming the table.
reset; ssm_ok "$counts" > "$work/ssm"
echo '{"mode":"counts","tables":[{"table": "pages", "rows": 3, "checksum": "zzz"}, {"table": "users", "rows": 1, "checksum": "bbb"}]}' > "$work/log.counts"
if out=$(target verify-data); then fail "accepted a mismatch: $out"; fi
grep -q "pages .*CONTENT DIFFERS" <<<"$out" && grep -q "users .*ROW COUNT DIFFERS" <<<"$out" && grep -q "MISMATCH in pages, users" <<<"$out" \
  || fail "mismatch output: $out"
pass "verify-data: a row-count or content difference fails and names the table"

# 10. legacy-sql surfaces psql's error, and legacy being down.
reset; echo '{"Status": "Failed", "StandardErrorContent": "ERROR:  relation \"pages\" does not exist"}' > "$work/ssm"
if out=$(TF="$work/terraform" AWS="$work/aws" "$repo/scripts/legacy-sql.sh" "$repo/scripts/table-counts.sql" 2>&1); then fail "accepted a failed command"; fi
grep -q 'legacy-sql: Failed: ERROR:  relation "pages" does not exist' <<<"$out" || fail "legacy-sql error: $out"
touch "$work/no-legacy"
if out=$(TF="$work/terraform" AWS="$work/aws" "$repo/scripts/legacy-sql.sh" "$repo/scripts/table-counts.sql" 2>&1); then fail "ran without legacy"; fi
grep -q "legacy is not up" <<<"$out" || fail "no-legacy message: $out"
pass "legacy-sql: fails with psql's error, or when legacy is down"

# --- cdc-lag -------------------------------------------------------------------------

# 11. Lag = RDS's time of first sight - legacy's time of the edit.
reset; ssm_ok "1|2026-12-09T10:00:00.250000Z" > "$work/ssm"
echo '{"mode":"watch","marker":"m","page_id":1,"first_poll_at":"2026-12-09T09:59:58.000000Z","seen_at":"2026-12-09T10:00:02.090000Z","polls":41}' > "$work/log.watch"
out=$(WARMUP=0 target cdc-lag) || fail "cdc-lag: $out"
grep -q '"name": "MODE", "value": "watch"' "$work/calls.log" && grep -q '"name": "MARKER", "value": "cdc-probe-' "$work/calls.log" || fail "watch task: $(calls)"
called_before "ecs wait tasks-running" "ssm send-command" || fail "edited legacy before the watcher ran: $(calls)"
grep -q "CDC lag: 1.84s" <<<"$out" || fail "lag: $out"
! grep -q "upper bound" <<<"$out" || fail "false late-watcher warning: $out"
pass "cdc-lag: starts the watcher, edits legacy once it runs, reports T1 - T0"

# 12. A watcher that started polling after the edit is flagged.
reset; ssm_ok "1|2026-12-09T10:00:00.250000Z" > "$work/ssm"
echo '{"mode":"watch","marker":"m","page_id":1,"first_poll_at":"2026-12-09T10:00:01.000000Z","seen_at":"2026-12-09T10:00:01.000000Z","polls":1}' > "$work/log.watch"
out=$(WARMUP=0 target cdc-lag) || fail "cdc-lag late: $out"
grep -q "upper bound; raise WARMUP" <<<"$out" || fail "no late-watcher warning: $out"
pass "cdc-lag: flags a watcher that started after the edit"

# 13. No pages on legacy: stops the watcher and says what to do.
reset; ssm_ok "" > "$work/ssm"
if out=$(WARMUP=0 target cdc-lag); then fail "accepted a legacy without pages"; fi
grep -q "legacy has no pages" <<<"$out" || fail "no-pages message: $out"
grep -q "ecs stop-task .*--task arn:aws:ecs:us-west-2:111122223333:task/wikijs/t1" "$work/calls.log" || fail "watcher left running"
pass "cdc-lag: with no page to edit, stops the watcher and explains"

# 13b. BEFORE_EDIT (the cutover's freeze) runs once the watcher runs, before the edit; if it
#      fails, the watcher is stopped and nothing is edited.
reset; ssm_ok "1|2026-12-09T10:00:00.250000Z" > "$work/ssm"
echo '{"mode":"watch","marker":"m","page_id":1,"first_poll_at":"2026-12-09T09:59:58.000000Z","seen_at":"2026-12-09T10:00:02.090000Z","polls":41}' > "$work/log.watch"
printf '#!/usr/bin/env bash\necho "aws hook" >> "%s/calls.log"\n[ ! -f "%s/hook-fails" ]\n' "$work" "$work" > "$work/hook"; chmod +x "$work/hook"
out=$(WARMUP=0 BEFORE_EDIT="$work/hook" target cdc-lag) || fail "cdc-lag with BEFORE_EDIT: $out"
called_before "ecs wait tasks-running" "aws hook" && called_before "aws hook" "ssm send-command" || fail "hook order: $(calls)"
reset; touch "$work/hook-fails"
out=$(WARMUP=0 BEFORE_EDIT="$work/hook" target cdc-lag) && fail "cdc-lag passed a failed BEFORE_EDIT"
grep -q "BEFORE_EDIT .* failed" <<<"$out" && grep -q "ecs stop-task" "$work/calls.log" && ! grep -q "ssm send-command" "$work/calls.log" || fail "failed hook: $out $(calls)"
rm -f "$work/hook-fails"
pass "cdc-lag: BEFORE_EDIT runs between the watcher's start and the edit; a failure stops the watcher"

# --- migrate-status ----------------------------------------------------------------

# 14. Status, tables, validation, CDC latency for this task's dimension, Wiki.js parked.
reset
echo '{"ReplicationTaskIdentifier": "wikijs-migrate", "Status": "running", "ReplicationTaskStats": {"FullLoadProgressPercent": 100, "TablesLoaded": 30, "TablesLoading": 0, "TablesQueued": 0, "TablesErrored": 0}}' > "$work/tasks"
echo '[{"TableState": "Table completed", "ValidationState": "Validated", "FullLoadRows": 40, "Inserts": 1, "Updates": 3, "Deletes": 0},
       {"TableState": "Table completed", "ValidationState": "Pending records", "FullLoadRows": 5, "Updates": 2, "ValidationFailedRecords": 0}]' > "$work/tables"
echo '{"Metrics": [{"Dimensions": [{"Name": "ReplicationInstanceIdentifier", "Value": "wikijs"}, {"Name": "ReplicationTaskIdentifier", "Value": "OLDSESSION"}]},
                   {"Dimensions": [{"Name": "ReplicationInstanceIdentifier", "Value": "wikijs"}, {"Name": "ReplicationTaskIdentifier", "Value": "TASKRESID"}]}]}' > "$work/metrics"
out=$(NOW=2026-12-09T10:02:00+00:00 target migrate-status) || fail "migrate-status: $out"
grep -q "task: *wikijs-migrate running" <<<"$out" || fail "task line: $out"
grep -q "full load: *100% | tables loaded 30 loading 0 queued 0 errored 0" <<<"$out" || fail "full load line: $out"
! grep -q "Traceback" <<<"$out" || fail "a helper crashed: $out"
grep -q "tables: *2 Table completed" <<<"$out" || fail "tables line: $out"
grep -q "validation: *1 Pending records, 1 Validated | failed records 0" <<<"$out" || fail "validation line: $out"
grep -q "rows: *full load 45 | CDC inserts 1 updates 5 deletes 0" <<<"$out" || fail "rows line: $out"
grep -q "CDC latency: Source 2.0s Target 3.0s" <<<"$out" || fail "latency line: $out"
grep -q "ReplicationTaskIdentifier,Value=TASKRESID" "$work/calls.log" && ! grep -q "OLDSESSION" <(grep get-metric-statistics "$work/calls.log") \
  || fail "must read this task's metrics only: $(calls)"
grep -q "start-time 2026-12-09T09:52:00+00:00 --end-time 2026-12-09T10:02:00+00:00" "$work/calls.log" || fail "metric window"
grep -q "Wiki.js: *desired 0, running 0 (parked for the migration)" <<<"$out" || fail "service line: $out"
pass "migrate-status: task, full load, tables, validation, this task's CDC latency, Wiki.js parked"

# 15. Before CDC has published any metric.
reset; echo '{"Metrics": []}' > "$work/metrics"
out=$(target migrate-status) || fail "migrate-status (no metrics): $out"
grep -q "CDC latency: no datapoints yet" <<<"$out" || fail "no-metrics line: $out"
pass "migrate-status: says when there are no CDC latency datapoints yet"
