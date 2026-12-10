#!/usr/bin/env bash
# The weights of wiki.<domain>'s two weighted A records (ADR-002): `legacy` (infra/legacy,
# A -> Elastic IP) and `aws` (infra/target/edge, alias -> CloudFront).
#   dns-weights.sh show               prints "legacy=<w> aws=<w>"
#   dns-weights.sh set <legacy> <aws> flips both in one Route 53 change batch, then waits
#                                     until Route 53 reports the change INSYNC
# Both records ignore weight changes in Terraform, so an apply never flips them back. `set`
# re-sends each record as Route 53 lists it, with only the weight changed, and does nothing
# when the weights already match. Prints the batch's submit and INSYNC times (lib.sh `now`).
# Optional: TF, AWS (binaries, for tests), REGION, EDGE (stack dir), INTERVAL.
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
REGION=${REGION:-us-west-2}
EDGE=${EDGE:-infra/target/edge}

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
say() { echo "dns-weights: $*"; }

zone=$("$TF" -chdir="$EDGE" output -raw hosted_zone_id 2>/dev/null) ||
  { echo "dns-weights: the edge layer is not up (no hosted_zone_id output)" >&2; exit 1; }
record=$("$TF" -chdir="$EDGE" output -json aws_record 2>/dev/null) ||
  { echo "dns-weights: the edge layer is not up (no aws_record output)" >&2; exit 1; }
fqdn=$(field "$record" 'd["fqdn"]')
fqdn=${fqdn%.}

sets=$("$AWS" route53 list-resource-record-sets --region "$REGION" --hosted-zone-id "$zone" \
  --start-record-name "$fqdn" --start-record-type A --max-items 10 --output json)
# Both records, as Route 53 holds them: {"legacy": {...}, "aws": {...}}. Fails naming a missing one.
records=$(python3 - "$sets" "$fqdn" <<'PY'
import json, sys
sets, fqdn = json.loads(sys.argv[1])["ResourceRecordSets"], sys.argv[2].rstrip(".") + "."
found = {r["SetIdentifier"]: r for r in sets
         if r["Name"] == fqdn and r["Type"] == "A" and r.get("SetIdentifier") in ("legacy", "aws")}
missing = [s for s in ("legacy", "aws") if s not in found]
if missing:
    sys.exit(f"dns-weights: {fqdn} has no weighted A record {', '.join(missing)} (is legacy and the edge layer up?)")
print(json.dumps(found))
PY
)
current="legacy=$(field "$records" 'd["legacy"]["Weight"]') aws=$(field "$records" 'd["aws"]["Weight"]')"

case "${1:-}" in
  show) echo "$current" ;;
  set)
    [ $# -eq 3 ] || { echo "usage: $0 set <legacy weight> <aws weight>" >&2; exit 2; }
    want="legacy=$2 aws=$3"
    if [ "$current" = "$want" ]; then say "already $want, nothing to change"; exit 0; fi
    batch=$(python3 - "$records" "$2" "$3" <<'PY'
import json, sys
records, weights = json.loads(sys.argv[1]), {"legacy": int(sys.argv[2]), "aws": int(sys.argv[3])}
changes = [{"Action": "UPSERT", "ResourceRecordSet": dict(records[s], Weight=weights[s])} for s in ("legacy", "aws")]
print(json.dumps({"Comment": f"wikijs-aws-migration cutover (#10): legacy={weights['legacy']} aws={weights['aws']}",
                  "Changes": changes}))
PY
)
    say "$current -> $want"
    submitted=$(now)
    id=$("$AWS" route53 change-resource-record-sets --region "$REGION" --hosted-zone-id "$zone" \
      --change-batch "$batch" --query ChangeInfo.Id --output text)
    say "submitted $id at $submitted"
    "$AWS" route53 wait resource-record-sets-changed --region "$REGION" --id "$id"
    say "INSYNC at $(now)"
    ;;
  *) echo "usage: $0 show | set <legacy weight> <aws weight>" >&2; exit 2 ;;
esac
