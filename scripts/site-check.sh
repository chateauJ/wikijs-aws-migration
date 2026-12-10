#!/usr/bin/env bash
# Seeded content check (#10): the home page, every seed page (seed/pages, by its front-matter
# path) and every seed asset (seed/assets, uploaded to the root folder) answer 200, each from
# the EXPECTed backend (lib.sh `backend`: cloudfront = the target, caddy = legacy).
# Through public DNS by default, as users reach the site; VIA=<CloudFront domain> sends every
# request to CloudFront instead (curl --connect-to), for the cutover's check before the flip.
# Needs: EXPECT (cloudfront | caddy | any), SITE_HOST or URL_BASE (e.g. http://localhost:3000).
# Optional: VIA, SEED_DIR (seed), CURL (binary, for tests), MAX_TIME (10 s per request).
set -euo pipefail

: "${EXPECT:?set EXPECT to cloudfront, caddy or any}"
CURL=${CURL:-curl}
MAX_TIME=${MAX_TIME:-10}
here=$(dirname "$0")
SEED_DIR=${SEED_DIR:-$here/../seed}
base=${URL_BASE:-https://${SITE_HOST:?set SITE_HOST or URL_BASE}}

# shellcheck source=scripts/lib.sh
. "$here/lib.sh"

# The paths: / and each seed page's `path:`, then each asset's file name.
paths=$(seed_paths "$SEED_DIR")
[ -n "$paths" ] || { echo "site-check: no seed pages under $SEED_DIR/pages" >&2; exit 1; }

bundle=$(mktemp "${TMPDIR:-/tmp}/site-check-ca.XXXXXX")
trap 'rm -f "$bundle"' EXIT
ca_bundle "$bundle"
via=()
[ -z "${VIA:-}" ] || via=(--connect-to "::$VIA")

n=0 bad=0
while read -r p; do
  out=$("$CURL" -s -o /dev/null -D - --cacert "$bundle" --max-time "$MAX_TIME" ${via[@]+"${via[@]}"} \
    -w '\n%{http_code}\n' "$base$p" 2>/dev/null | tr -d '\r' || true)
  code=$(tail -1 <<<"$out")
  if [ "${code:-000}" = 000 ]; then who=none; else who=$(backend <<<"$out"); fi
  n=$((n + 1))
  if [ "$code" != 200 ] || { [ "$EXPECT" != any ] && [ "$who" != "$EXPECT" ]; }; then
    echo "site-check: FAIL $p: ${code:-000} from $who (want 200 from $EXPECT)" >&2
    bad=$((bad + 1))
  fi
done <<<"$paths"

where="$base${VIA:+ via $VIA}"
if [ "$bad" -gt 0 ]; then
  echo "site-check: $bad of $n failed at $where" >&2
  exit 1
fi
echo "site-check: all $n seed paths (pages and assets) answered 200 from $EXPECT at $where"
