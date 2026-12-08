#!/usr/bin/env bash
# Issue #8 done-when, run against live AWS by `make edge-check`:
#   1. https://wiki.<domain> through CloudFront (curl --connect-to, so DNS is not involved)
#      answers 200 from the target, with CloudFront's Via header;
#   2. a SQL-injection query string gets a 403 from WAF;
#   3. public DNS still answers only with legacy: every answer from every authoritative name
#      server is the legacy Elastic IP.
# Needs: SITE_HOST (wiki.<domain>), DOMAIN, CF_DOMAIN (the distribution's *.cloudfront.net name),
#        LEGACY_IP (legacy's public_ip output).
# Optional: TIMEOUT seconds (600) to wait for the distribution, INTERVAL (15), DNS_TRIES (10),
#           CURL and DIG (binaries, for tests).
set -euo pipefail

: "${SITE_HOST:?}" "${DOMAIN:?}" "${CF_DOMAIN:?}" "${LEGACY_IP:?}"
TIMEOUT=${TIMEOUT:-600}
INTERVAL=${INTERVAL:-15}
DNS_TRIES=${DNS_TRIES:-10}
CURL=${CURL:-curl}
DIG=${DIG:-dig}

via_cf=(--connect-to "::$CF_DOMAIN" --max-time 15)
fails=0
ok()  { echo "edge-check: ok   $*"; }
bad() { echo "edge-check: FAIL $*" >&2; fails=$((fails + 1)); }

# 1. The target wiki through CloudFront. A new distribution can take minutes to deploy.
start=$SECONDS
while :; do
  headers=$("$CURL" -s -o /dev/null -D - "${via_cf[@]}" "https://$SITE_HOST/healthz" | tr -d "\r" || true)
  code=$(printf '%s\n' "$headers" | awk 'toupper($1) ~ /^HTTP\// {c=$2} END {print c}')
  [ "$code" = 200 ] && break
  if [ $((SECONDS - start)) -ge "$TIMEOUT" ]; then break; fi
  sleep "$INTERVAL"
done
if [ "$code" = 200 ] && printf '%s\n' "$headers" | grep -qi '^via:.*cloudfront'; then
  ok "https://$SITE_HOST/healthz via $CF_DOMAIN: 200 from CloudFront"
else
  bad "https://$SITE_HOST/healthz via $CF_DOMAIN: ${code:-no answer} after $((SECONDS - start))s (want 200 with a CloudFront Via header)"
fi

# 2. WAF blocks SQL injection in the query string: ?id=1' UNION SELECT username,password FROM users--
sqli="id=1%27%20UNION%20SELECT%20username%2Cpassword%20FROM%20users--"
code=$("$CURL" -s -o /dev/null -w '%{http_code}' "${via_cf[@]}" "https://$SITE_HOST/?$sqli" || true)
if [ "$code" = 403 ]; then ok "SQLi query string: 403"; else bad "SQLi query string: ${code:-no answer} (want 403)"; fi

# 3. Public DNS: ask each authoritative server directly, so no resolver cache is involved.
servers=$("$DIG" +short NS "$DOMAIN" | sed 's/\.$//')
[ -n "$servers" ] || bad "no NS records for $DOMAIN"
others=""
for ns in $servers; do
  for _ in $(seq "$DNS_TRIES"); do
    for ip in $("$DIG" +short A "$SITE_HOST" "@$ns"); do
      [ "$ip" = "$LEGACY_IP" ] || others="$others $ns:$ip"
    done
  done
done
if [ -n "$servers" ] && [ -z "$others" ]; then
  ok "$SITE_HOST resolves only to legacy $LEGACY_IP ($(echo $servers | wc -w | tr -d ' ') name servers x $DNS_TRIES)"
elif [ -n "$others" ]; then
  bad "$SITE_HOST also resolved to:$others (want only legacy $LEGACY_IP)"
fi

[ "$fails" -eq 0 ] || exit 1
echo "edge-check: all passed"
