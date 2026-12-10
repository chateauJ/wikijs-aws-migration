#!/usr/bin/env bash
# `make edit-check MODE=save|absent EXPECT=cloudfront|caddy` (#10; runbook steps 4.3 and 5.3):
# a scripted editor's save, through public DNS, as the Wiki.js administrator (scripts/edit-check.js).
#   MODE=save    appends a new marker to a seed page and reads it back; stamps
#                `test_edit_saved <marker> <backend>` into $RESULTS/timeline.log
#   MODE=absent  checks that the last saved marker (MARKER overrides it) is not on the page;
#                stamps `test_edit_absent <marker> <backend>`
# After the cutover, save with EXPECT=cloudfront: the write a rollback loses. After the
# rollback, absent then save, with EXPECT=caddy: the target's write didn't come back, and
# legacy takes writes again. The login is legacy's admin secret; DMS copied it to the target.
# Needs: MODE, EXPECT, RESULTS (directory), SITE_HOST.
# Optional: TF, AWS, NODE (binaries, for tests), LEGACY (stack dir), MARKER, EDIT_PAGE.
set -euo pipefail

: "${MODE:?set MODE (save or absent)}" "${EXPECT:?set EXPECT (cloudfront, caddy or any)}"
: "${RESULTS:?set RESULTS}" "${SITE_HOST:?set SITE_HOST}"
TF=${TF:-terraform}
AWS=${AWS:-aws}
NODE=${NODE:-node}
LEGACY=${LEGACY:-infra/legacy}
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/.." && pwd)
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"
mkdir -p "$RESULTS"
timeline="$RESULTS/timeline.log"

case "$MODE" in
  save) marker=${MARKER:-$(date -u +%Y%m%dt%H%M%Sz)-$RANDOM} ;;
  absent)
    marker=${MARKER:-$(awk '$2 == "test_edit_saved" {m = $3} END {print m}' "$timeline" 2>/dev/null || true)}
    [ -n "$marker" ] || { echo "edit-check: no test_edit_saved in $timeline; give MARKER" >&2; exit 1; } ;;
  *) echo "edit-check: MODE must be save or absent" >&2; exit 2 ;;
esac

arn=$("$TF" -chdir="$LEGACY" output -raw admin_secret_arn) ||
  { echo "edit-check: legacy is not up (no admin_secret_arn output)" >&2; exit 1; }
secret=$("$AWS" secretsmanager get-secret-value --secret-id "$arn" --query SecretString --output text)
out=$(WIKI_URL="https://$SITE_HOST" WIKI_CA_FILE="$repo/seed/letsencrypt-staging-roots.pem" \
  WIKI_ADMIN_EMAIL=$(field "$secret" 'd["username"]') WIKI_ADMIN_PASSWORD=$(field "$secret" 'd["password"]') \
  MODE=$MODE MARKER=$marker EXPECT=$EXPECT "$NODE" "$here/edit-check.js")
echo "edit-check: $out"
event=test_edit_saved; [ "$MODE" = absent ] && event=test_edit_absent
echo "edit-check: $(stamp "$timeline" "$event" "$marker" "$(field "$out" 'd["backend"]')")"
