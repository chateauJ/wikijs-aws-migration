#!/usr/bin/env bash
# Wait for the legacy site (Issue #3) to serve Wiki.js over TLS, then print the certificate's
# issuer. Called by `make legacy-up` after the apply, which sets:
#   SITE_HOST   wiki.<domain>
#   PUBLIC_IP   the host's Elastic IP; requests go straight to it (curl --resolve), so neither a
#               cached NXDOMAIN nor the `aws` weighted record (#8) can answer instead
#   ACME_CA     staging or production. Staging certificates chain to a root that isn't
#               trusted, so only the production CA is verified here.
# Optional: TIMEOUT seconds (900), INTERVAL seconds (15), CURL and OPENSSL (binaries, for tests).
set -euo pipefail

: "${SITE_HOST:?}" "${PUBLIC_IP:?}" "${ACME_CA:?}"
TIMEOUT=${TIMEOUT:-900}
INTERVAL=${INTERVAL:-15}
CURL=${CURL:-curl}
OPENSSL=${OPENSSL:-openssl}

verify=()
[ "$ACME_CA" = production ] || verify=(--insecure)

start=$SECONDS
echo "legacy-wait: waiting up to ${TIMEOUT}s for https://$SITE_HOST/healthz (at $PUBLIC_IP, $ACME_CA CA)"
while :; do
  code=$("$CURL" -s -o /dev/null -w '%{http_code}' --max-time 10 ${verify[@]+"${verify[@]}"} \
    --resolve "$SITE_HOST:443:$PUBLIC_IP" "https://$SITE_HOST/healthz" || true)
  [ "$code" = 200 ] && break
  if [ $((SECONDS - start)) -ge "$TIMEOUT" ]; then
    echo "legacy-wait: no 200 after ${TIMEOUT}s (last: ${code:-none}). Boot log:" >&2
    echo "  aws ssm start-session --target <instance_id>, then: sudo tail /var/log/legacy-bootstrap.log" >&2
    exit 1
  fi
  sleep "$INTERVAL"
done

issuer=$("$OPENSSL" s_client -connect "$PUBLIC_IP:443" -servername "$SITE_HOST" </dev/null 2>/dev/null \
  | "$OPENSSL" x509 -noout -issuer 2>/dev/null || true)
echo "legacy-wait: https://$SITE_HOST is up after $((SECONDS - start))s; certificate ${issuer:-issuer unknown}"
