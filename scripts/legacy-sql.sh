#!/usr/bin/env bash
# Run a SQL file on legacy Postgres and print psql's output (unaligned, tuples only).
#   legacy-sql.sh <file.sql>
# Goes through SSM Run Command, as the legacy host allows no SSH (#3): the host pipes the SQL
# (sent base64-encoded, so nothing needs quoting) into psql in the db container, as the
# wikijs superuser over the local socket. Fails with psql's error if the SQL fails.
# Optional: TF, AWS (binaries, for tests), REGION, LEGACY (stack dir), TIMEOUT (s, default 120).
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
LEGACY=${LEGACY:-infra/legacy}
TIMEOUT=${TIMEOUT:-120}

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

[ $# -eq 1 ] || { echo "usage: $0 <file.sql>" >&2; exit 2; }
instance=$("$TF" -chdir="$LEGACY" output -raw instance_id) ||
  { echo "legacy-sql: legacy is not up (no instance_id output); run 'make legacy-up'" >&2; exit 1; }

sql_b64=$(base64 < "$1" | tr -d '\n')
command="cd /opt/legacy && echo $sql_b64 | base64 -d | docker compose exec -T db psql -U wikijs -d wiki -X -q -A -t -v ON_ERROR_STOP=1"
params=$(python3 -c 'import json, sys; print(json.dumps({"commands": [sys.argv[1]]}))' "$command")

id=$("$AWS" ssm send-command --region "$REGION" --instance-ids "$instance" \
  --document-name AWS-RunShellScript --comment "wikijs-aws-migration: legacy SQL" \
  --parameters "$params" --query Command.CommandId --output text)

deadline=$((SECONDS + TIMEOUT))
while :; do
  # Right after send-command the invocation may not exist yet: that's "Pending" here.
  inv=$("$AWS" ssm get-command-invocation --region "$REGION" --command-id "$id" --instance-id "$instance" \
    --output json 2>/dev/null) || inv='{"Status": "Pending"}'
  status=$(field "$inv" 'd["Status"]')
  case "$status" in
    Pending|InProgress|Delayed) ;;
    Success) field "$inv" 'd["StandardOutputContent"]'; exit 0 ;;
    *)
      echo "legacy-sql: $status: $(field "$inv" 'd.get("StandardErrorContent", "")')" >&2
      exit 1 ;;
  esac
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "legacy-sql: command $id still $status after ${TIMEOUT}s" >&2
    exit 1
  fi
  sleep "${INTERVAL:-2}"
done
