#!/usr/bin/env bash
# `make loadtest LABEL=legacy|target` (#10): run loadtest/scenario.js (k6) against the live site
# and keep k6's summary as $RESULTS/k6-<LABEL>.json; then print p95, error rate and checks.
# LABEL legacy expects every answer from Caddy, before the cutover; target expects CloudFront,
# after it. The site is reached through public DNS, as users reach it.
# k6 runs from the pinned grafana/k6 image (no local install), trusting the system roots plus
# Let's Encrypt's staging roots (seed/), so legacy on either ACME CA verifies. K6=<binary> runs a local
# k6 instead (then a staging legacy needs LETSENCRYPT=production, or it won't verify).
# Needs: LABEL, RESULTS (directory), SITE_HOST or URL_BASE (e.g. http://localhost:3000; from
# Docker, http://host.docker.internal:3000).
# Optional: EXPECT (caddy, cloudfront or any; from LABEL), RATE, DURATION, K6, DOCKER,
#   SEED_DIR (seed).
set -euo pipefail

: "${LABEL:?set LABEL (legacy or target)}" "${RESULTS:?set RESULTS (a directory)}"
DOCKER=${DOCKER:-docker}
K6_IMAGE=${K6_IMAGE:-grafana/k6:2.4.0@sha256:d41bb79cd8de5a7ad619b53570e3712633e8bff0937010a5c6c57a4747e7a276}
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/.." && pwd)
SEED_DIR=${SEED_DIR:-$repo/seed}
base=${URL_BASE:-https://${SITE_HOST:?set SITE_HOST or URL_BASE}}
case "${EXPECT:-$LABEL}" in
  legacy|caddy) expect=caddy ;;
  target|cloudfront) expect=cloudfront ;;
  any) expect=any ;;
  *) echo "loadtest: set EXPECT (caddy, cloudfront or any) for LABEL $LABEL" >&2; exit 2 ;;
esac

# shellcheck source=scripts/lib.sh
. "$here/lib.sh"

urls=$(seed_paths "$SEED_DIR" | paste -sd, -)
mkdir -p "$RESULTS"
results=$(cd "$RESULTS" && pwd)
out="$results/k6-$LABEL.json"
args=(run --quiet --no-usage-report -e "BASE_URL=$base" -e "URLS=$urls" -e "EXPECT=$expect"
      -e "RATE=${RATE:-3}" -e "DURATION=${DURATION:-2m}")

echo "loadtest: $LABEL: ${RATE:-3}/s for ${DURATION:-2m} against $base, expecting $expect; summary in $out"
status=0
if [ -n "${K6:-}" ]; then
  "$K6" "${args[@]}" --summary-export "$out" "$repo/loadtest/scenario.js" || status=$?
else
  # SSL_CERT_DIR adds the staging roots to the image's system roots file (Go reads both). As
  # this user, so k6 can write the summary into the mounted results directory. Docker Desktop
  # shares only some host paths (/Users, not $TMPDIR), so every mount is in the repo.
  "$DOCKER" run --rm -i --user "$(id -u):$(id -g)" -e SSL_CERT_DIR=/staging-roots \
    -v "$repo/seed/letsencrypt-staging-roots.pem:/staging-roots/le-staging.pem:ro" \
    -v "$repo/loadtest:/loadtest:ro" -v "$results:/results" \
    "$K6_IMAGE" "${args[@]}" --summary-export "/results/k6-$LABEL.json" /loadtest/scenario.js || status=$?
fi
[ -f "$out" ] || { echo "loadtest: k6 wrote no summary (exit $status)" >&2; exit 1; }

python3 - "$out" "$LABEL" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))["metrics"]
d, f, c = m["http_req_duration"], m["http_req_failed"], m.get("checks", {})
checks = c.get("passes", 0), c.get("passes", 0) + c.get("fails", 0)
print(f"loadtest: {sys.argv[2]}: {m['http_reqs']['count']} requests, p95 {d['p(95)']:.1f} ms "
      f"(median {d['med']:.1f}, p99 {d['p(99)']:.1f}), errors {100 * f['value']:.2f}%, checks {checks[0]}/{checks[1]}")
PY
# k6 exits 99 when a threshold fails (errors >= 1% or a check under 99%).
[ "$status" -eq 0 ] || { echo "loadtest: k6 exited $status (99: a threshold failed)" >&2; exit "$status"; }
