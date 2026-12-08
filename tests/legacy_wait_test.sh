#!/usr/bin/env bash
# Tests for scripts/legacy-wait.sh with fake curl and openssl, so it makes no network calls.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/legacy-wait-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

# curl answers with the next line of $STATE/codes (the last one repeats) and logs its args.
cat > "$work/curl" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$STATE/curl.log"
n=$(wc -l < "$STATE/curl.log" | tr -d ' ')
code=$(sed -n "${n}p" "$STATE/codes"); [ -n "$code" ] || code=$(tail -1 "$STATE/codes")
printf '%s' "$code"
FAKE
cat > "$work/openssl" <<'FAKE'
#!/usr/bin/env bash
case "$1" in s_client) echo CERT ;; x509) cat >/dev/null; echo "issuer=C=US, O=(STAGING) Let's Encrypt, CN=(STAGING) Fake R1" ;; esac
FAKE
chmod +x "$work/curl" "$work/openssl"
export STATE="$work"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
run() { # acme_ca timeout codes...
  local ca=$1 timeout=$2; shift 2
  printf '%s\n' "$@" > "$work/codes"; : > "$work/curl.log"
  SITE_HOST=wiki.example.test PUBLIC_IP=198.51.100.10 ACME_CA="$ca" TIMEOUT="$timeout" INTERVAL=0 \
    CURL="$work/curl" OPENSSL="$work/openssl" "$repo/scripts/legacy-wait.sh" 2>&1
}

# 1. Retries until 200, pins the request to the EIP, and skips verification for staging.
out=$(run staging 60 000 502 200) || fail "staging wait failed: $out"
[ "$(wc -l < "$work/curl.log" | tr -d ' ')" -eq 3 ] || fail "expected 3 attempts: $(cat "$work/curl.log")"
grep -q -- '--resolve wiki.example.test:443:198.51.100.10 https://wiki.example.test/healthz' "$work/curl.log" || fail "request not pinned to the EIP"
grep -q -- '--insecure' "$work/curl.log" || fail "staging certificate should not be verified"
[[ "$out" == *"is up after"*"(STAGING) Fake R1"* ]] || fail "missing up/issuer line: $out"
pass "retries until 200, pinned to the EIP, prints the issuer"

# 2. Production certificates are verified.
out=$(run production 60 200) || fail "production wait failed: $out"
if grep -q -- '--insecure' "$work/curl.log"; then fail "production certificate must be verified"; fi
pass "production CA is verified"

# 3. Gives up with a hint when the site never answers.
if out=$(run staging 0 000); then fail "should fail when the site never answers"; fi
[[ "$out" == *"no 200 after 0s"*"legacy-bootstrap.log"* ]] || fail "missing timeout hint: $out"
pass "times out with a pointer to the boot log"
