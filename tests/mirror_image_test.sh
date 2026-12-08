#!/usr/bin/env bash
# Tests for scripts/mirror-image.sh (via `make mirror-image`) with fake aws and crane binaries,
# so it makes no AWS or registry calls.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/mirror-image-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

PIN=sha256:1111111111111111111111111111111111111111111111111111111111111111
OTHER=sha256:2222222222222222222222222222222222222222222222222222222222222222
ECR=123456789012.dkr.ecr.us-west-2.amazonaws.com/wikijs:9.9.9

cat > "$work/aws" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2" in
  "sts get-caller-identity") echo 123456789012 ;;
  "ecr get-login-password") echo fake-token ;;
  *) echo "unexpected aws $*" >&2; exit 1 ;;
esac
FAKE

# State lives in files: UPSTREAM_DIGEST (what the tag serves), ECR_DIGEST (empty = no image).
cat > "$work/crane" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$STATE/crane.log"
case "$1" in
  auth) cat >/dev/null ;;
  digest)
    if [[ "$*" == *"docker.io/requarks/wiki:"* ]]; then cat "$STATE/upstream"
    elif [ -s "$STATE/ecr" ]; then cat "$STATE/ecr"
    else echo "MANIFEST_UNKNOWN" >&2; exit 1; fi ;;
  copy) echo "${2#*@}" > "$STATE/ecr" ;;
  *) exit 1 ;;
esac
FAKE
chmod +x "$work/aws" "$work/crane"
export STATE="$work"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
run() {
  : > "$work/crane.log"
  make -s -C "$repo" mirror-image AWS="$work/aws" CRANE="$work/crane" \
    WIKIJS_TAG=9.9.9 WIKIJS_DIGEST="$PIN" 2>&1
}

# 1. Empty repo: copies by digest and prints the digest-pinned URI.
echo "$PIN" > "$work/upstream"; : > "$work/ecr"
out=$(run) || fail "fresh mirror failed: $out"
grep -q "^copy docker.io/requarks/wiki@$PIN $ECR$" "$work/crane.log" || fail "no copy by digest: $(cat "$work/crane.log")"
grep -q "auth login 123456789012.dkr.ecr.us-west-2.amazonaws.com -u AWS --password-stdin" "$work/crane.log" || fail "no ECR login"
grep -q "digest --platform linux/arm64 docker.io/requarks/wiki:9.9.9" "$work/crane.log" || fail "upstream not checked for linux/arm64"
[[ "$(tail -1 <<<"$out")" == "123456789012.dkr.ecr.us-west-2.amazonaws.com/wikijs@$PIN" ]] || fail "last line: $out"
pass "copies the pinned digest into an empty repo"

# 2. Already mirrored: no copy.
out=$(run) || fail "re-run failed: $out"
grep -q "already holds" <<<"$out" || fail "expected already-mirrored message: $out"
! grep -q "^copy" "$work/crane.log" || fail "copied again"
pass "idempotent when ECR already holds the digest"

# 3. ECR tag holds another image: refuse (tags are immutable).
echo "$OTHER" > "$work/ecr"
if out=$(run); then fail "accepted a different image at the tag"; fi
grep -q "tags are immutable" <<<"$out" || fail "no immutable-tag message: $out"
! grep -q "^copy" "$work/crane.log" || fail "copied over a different image"
pass "refuses when the ECR tag holds another digest"

# 4. Upstream tag re-pushed (or pin typo): refuse before touching AWS.
echo "$OTHER" > "$work/upstream"; : > "$work/ecr"
if out=$(run); then fail "accepted a moved upstream tag"; fi
grep -q "pinned $PIN" <<<"$out" || fail "no pin mismatch message: $out"
! grep -q "^auth\|^copy" "$work/crane.log" || fail "touched ECR despite the mismatch"
pass "refuses when upstream no longer matches the pin"
