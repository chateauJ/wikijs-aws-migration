#!/usr/bin/env bash
# `make backup-now` (#22, ADR-001 Amendment 2 step 2): one on-demand AWS Backup job for the
# target RDS instance into the foundation vault, run as the foundation's wikijs-backup role,
# with lifecycle DeleteAfterDays = 1 so the recovery point expires by itself. Waits until the
# job completes, prints the recovery point ARN and its creation time, and stamps
#   backup_started <job id>
#   backup_completed <recovery point ARN> <recovery point creation time, UTC>
# into $DRILL_LOG. Refuses while the DMS task runs (step 1).
# Needs: DRILL_LOG. Optional: TF, AWS (binaries, for tests), REGION, FOUNDATION, DATA, DMS_DIR
#   (stack dirs), BACKUP_TIMEOUT (s, 3600), INTERVAL (s between polls, 15).
set -euo pipefail

: "${DRILL_LOG:?set DRILL_LOG}"
TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
FOUNDATION=${FOUNDATION:-infra/foundation}
DATA=${DATA:-infra/target/data}
DMS_DIR=${DMS_DIR:-infra/target/dms}
BACKUP_TIMEOUT=${BACKUP_TIMEOUT:-3600}
INTERVAL=${INTERVAL:-15}

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
say() { echo "backup-now: $*"; }
die() { echo "backup-now: $*" >&2; exit 1; }
mkdir -p "$(dirname "$DRILL_LOG")"

vault=$("$TF" -chdir="$FOUNDATION" output -raw backup_vault_name)
role=$("$TF" -chdir="$FOUNDATION" output -raw backup_role_arn 2>/dev/null) ||
  die "foundation has no backup_role_arn output: run 'make foundation-up' (#22 adds the role)"
db=$("$TF" -chdir="$DATA" output -raw db_instance_arn 2>/dev/null) ||
  die "the data layer is not up (no db_instance_arn output): run 'make target-up'"
require_dms_stopped backup-now

job=$("$AWS" backup start-backup-job --region "$REGION" --backup-vault-name "$vault" \
  --resource-arn "$db" --iam-role-arn "$role" --lifecycle DeleteAfterDays=1 \
  --query BackupJobId --output text)
stamp "$DRILL_LOG" backup_started "$job" >/dev/null
say "job $job started: $db into vault $vault (deleted after 1 day)"

deadline=$((SECONDS + BACKUP_TIMEOUT))
last=""
while :; do
  j=$("$AWS" backup describe-backup-job --region "$REGION" --backup-job-id "$job" --output json)
  state=$(field "$j" 'd["State"]')
  case "$state" in
    COMPLETED) break ;;
    FAILED|ABORTED|EXPIRED|PARTIAL) die "job $job ended $state: $(field "$j" 'd.get("StatusMessage")')" ;;
  esac
  [ "$state" = "$last" ] || say "job $job: $state"
  last=$state
  [ "$SECONDS" -lt "$deadline" ] || die "job $job is still $state after $BACKUP_TIMEOUT s"
  sleep "$INTERVAL"
done

rp=$(field "$j" 'd["RecoveryPointArn"]')
created=$(utc "$("$AWS" backup describe-recovery-point --region "$REGION" --backup-vault-name "$vault" \
  --recovery-point-arn "$rp" --query CreationDate --output text)")
stamp "$DRILL_LOG" backup_completed "$rp" "$created" >/dev/null
say "job $job: COMPLETED"
say "recovery point: $rp"
say "created:        $created"
say "next: make drill-canary, then make restore-drill BACKUP_ARN=$rp"
