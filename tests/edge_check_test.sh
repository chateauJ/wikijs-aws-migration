#!/usr/bin/env bash
# Tests for scripts/edge-check.sh with fake curl and dig, so it makes no network calls.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/edge-check-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

# curl: /healthz answers with the next line of $STATE/health (the last repeats), with a
# CloudFront Via header unless $STATE/novia exists; the SQLi request answers $STATE/sqli.
cat > "$work/curl" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$STATE/curl.log"
case "$*" in
  *"/healthz"*)
    n=$(grep -c healthz "$STATE/curl.log")
    code=$(sed -n "${n}p" "$STATE/health"); [ -n "$code" ] || code=$(tail -1 "$STATE/health")
    printf 'HTTP/2 %s\r\n' "$code"
    [ -f "$STATE/novia" ] || printf 'via: 1.1 abc.cloudfront.net (CloudFront)\r\n'
    ;;
  *) cat "$STATE/sqli" ;;
esac
FAKE
# dig: NS gives two servers; A answers come from $STATE/answers (one per line, all returned).
cat > "$work/dig" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$STATE/dig.log"
case "$*" in
  *" NS "*) printf 'ns-1.awsdns-01.org.\nns-2.awsdns-02.net.\n' ;;
  *) cat "$STATE/answers" ;;
esac
FAKE
chmod +x "$work/curl" "$work/dig"
export STATE="$work"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
run() { # health_codes sqli_code dns_answers...
  printf '%s\n' $1 > "$work/health"; printf '%s' "$2" > "$work/sqli"; shift 2
  printf '%s\n' "$@" > "$work/answers"; : > "$work/curl.log"; : > "$work/dig.log"
  SITE_HOST=wiki.example.test DOMAIN=example.test CF_DOMAIN=d111.cloudfront.net \
    LEGACY_IP=198.51.100.10 TIMEOUT="${TIMEOUT:-60}" INTERVAL=0 DNS_TRIES=3 \
    CURL="$work/curl" DIG="$work/dig" "$repo/scripts/edge-check.sh" 2>&1
}

# 1. All three conditions hold, after the distribution finishes deploying.
out=$(run "000 502 200" 403 198.51.100.10) || fail "should pass: $out"
[ "$(grep -c healthz "$work/curl.log")" -eq 3 ] || fail "expected 3 health attempts"
grep -qE -- '--connect-to ::d111.cloudfront.net .*https://wiki.example.test/healthz' "$work/curl.log" || fail "health not sent via CloudFront"
grep -qE -- '--connect-to ::d111.cloudfront.net .*https://wiki.example.test/\?id=1%27%20UNION' "$work/curl.log" || fail "SQLi not sent via CloudFront"
[ "$(grep -c '@ns-' "$work/dig.log")" -eq 6 ] || fail "expected 3 queries to each of 2 name servers: $(cat "$work/dig.log")"
grep -q 'wiki.example.test @ns-1.awsdns-01.org$' "$work/dig.log" || fail "NS trailing dot not stripped"
[[ "$out" == *"all passed"* ]] || fail "missing summary: $out"
pass "passes: target via CloudFront, SQLi 403, DNS legacy only"

# 2. A CloudFront answer in public DNS fails the check.
if out=$(run 200 403 198.51.100.10 13.32.0.1); then fail "should fail when DNS returns CloudFront: $out"; fi
[[ "$out" == *"also resolved to:"*"13.32.0.1"* ]] || fail "missing DNS detail: $out"
pass "fails when public DNS returns anything but legacy"

# 3. SQLi that is not blocked fails the check.
if out=$(run 200 200 198.51.100.10); then fail "should fail when SQLi is not blocked"; fi
[[ "$out" == *"SQLi query string: 200 (want 403)"* ]] || fail "missing SQLi detail: $out"
pass "fails when WAF lets SQLi through"

# 4. A 200 that did not come through CloudFront fails; so does a distribution that never answers.
touch "$work/novia"
if out=$(run 200 403 198.51.100.10); then fail "should fail without a CloudFront Via header"; fi
rm "$work/novia"
pass "fails without CloudFront's Via header"
if out=$(TIMEOUT=0 run 502 403 198.51.100.10); then fail "should fail when the target never answers 200"; fi
[[ "$out" == *"healthz via d111.cloudfront.net: 502"* ]] || fail "missing health detail: $out"
pass "times out when the target never answers 200"

echo "edge_check_test: all passed"
