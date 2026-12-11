#!/usr/bin/env bash
# The restore drill's Wiki.js checks (#22), on the target whatever public DNS answers: requests
# go to the CloudFront distribution's address with wiki.<domain> as the name (TLS and Host), as
# `site-check VIA=` does, and every answer must come from CloudFront (scripts/drill-wiki.js).
# The login is legacy's admin secret: DMS copied the admin user to RDS (#9).
#   drill-wiki.sh canary  `make drill-canary` (ADR-001 Amendment 2 step 3): after `make backup-now`,
#                         writes the page canary-after-backup and stamps
#                         `canary_saved canary-after-backup <marker> <backend>` into $DRILL_LOG
#   drill-wiki.sh verify  run by drill-verify.sh (step 7): every seed page present once, the canary
#                         absent; prints one JSON line
# Needs: SITE_HOST, DRILL_LOG. Optional: TF, AWS, NODE (binaries, for tests), EDGE, LEGACY (stack
#   dirs), CONNECT_IP (skips resolving the distribution, for tests).
set -euo pipefail

mode=${1:-}
: "${SITE_HOST:?set SITE_HOST}" "${DRILL_LOG:?set DRILL_LOG}"
TF=${TF:-terraform}
AWS=${AWS:-aws}
NODE=${NODE:-node}
EDGE=${EDGE:-infra/target/edge}
LEGACY=${LEGACY:-infra/legacy}
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/.." && pwd)
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
die() { echo "drill-wiki: $*" >&2; exit 1; }

case "$mode" in
  canary)
    [ -n "$(last_event "$DRILL_LOG" backup_completed)" ] ||
      die "no backup_completed in $DRILL_LOG: run 'make backup-now' first (a canary written before the backup proves nothing)"
    marker=$(date -u +%Y%m%dt%H%M%Sz)-$RANDOM ;;
  verify) marker="" ;;
  *) echo "usage: $0 canary|verify" >&2; exit 2 ;;
esac

cf=$("$TF" -chdir="$EDGE" output -raw distribution_domain_name 2>/dev/null) ||
  die "the edge layer is not up (no distribution_domain_name output)"
ip=${CONNECT_IP:-$(ipv4 "$cf")}
arn=$("$TF" -chdir="$LEGACY" output -raw admin_secret_arn 2>/dev/null) ||
  die "legacy is not up (no admin_secret_arn output); its admin login is the one DMS copied"
secret=$("$AWS" secretsmanager get-secret-value --secret-id "$arn" --query SecretString --output text)

out=$(WIKI_URL="https://$SITE_HOST" WIKI_CONNECT_IP=$ip WIKI_CA_FILE="$repo/seed/letsencrypt-staging-roots.pem" \
  WIKI_ADMIN_EMAIL=$(field "$secret" 'd["username"]') WIKI_ADMIN_PASSWORD=$(field "$secret" 'd["password"]') \
  MODE=$mode MARKER=$marker EXPECT=cloudfront SEED_DIR="$repo/seed" "$NODE" "$here/drill-wiki.js")

if [ "$mode" = verify ]; then
  echo "$out"
  exit 0
fi
echo "drill-wiki: $out (via $cf, $ip)"
echo "drill-wiki: $(stamp "$DRILL_LOG" canary_saved "$(field "$out" 'd["page"]')" "$marker" "$(field "$out" 'd["backend"]')")"
echo "drill-wiki: next: make restore-drill BACKUP_ARN=$(last_event "$DRILL_LOG" backup_completed | awk '{print $3}')"
