#!/usr/bin/env bash
# Tests for `make down`: it must never touch foundation/bootstrap and must be a
# no-op when no per-session stack has resources. Uses a fake terraform binary,
# so it makes no AWS calls.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/make-down-test.XXXXXX")

cleanup() {
  rm -f "$work/terraform" "$work/tf.log" \
        "$work/legacy/main.tf" "$work/legacy/.deployed" "$work/network/main.tf"
  rmdir "$work/legacy" "$work/network" "$work" 2>/dev/null || true
}
trap cleanup EXIT

fake_tf="$work/terraform"
log="$work/tf.log"
cat > "$fake_tf" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$TF_LOG_FILE"
# `state list` prints a resource only for stacks marked as deployed.
if [[ "$*" == *"state list"* ]]; then
  dir=${1#-chdir=}
  [[ -f "$dir/.deployed" ]] && echo "aws_instance.fake"
fi
exit 0
FAKE
chmod +x "$fake_tf"
export TF_LOG_FILE="$log"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
mk() { make -s -C "$repo" TF="$fake_tf" "$@" 2>&1; }

# 1. Guard: foundation or bootstrap in the down list aborts before any terraform call.
for forbidden in infra/foundation infra/bootstrap; do
  : > "$log"
  if out=$(mk down DOWN_STACKS="$forbidden"); then fail "down accepted $forbidden"; fi
  grep -q "refusing to destroy persistent stack" <<<"$out" || fail "no refusal message for $forbidden"
  [[ ! -s "$log" ]] || fail "terraform was called despite the guard ($forbidden)"
done
pass "guard refuses foundation and bootstrap"

# 2. Only foundation deployed (no per-session stack exists yet): no-op.
: > "$log"
out=$(mk down DOWN_STACKS="$work/missing/legacy $work/missing/network")
grep -q "nothing to destroy" <<<"$out" || fail "expected no-op message, got: $out"
[[ ! -s "$log" ]] || fail "terraform called with no stacks present"
pass "no-op when only foundation is deployed"

# 3. Stack dirs exist but hold no resources: skipped, no destroy.
mkdir -p "$work/legacy" "$work/network"
touch "$work/legacy/main.tf" "$work/network/main.tf"
: > "$log"
out=$(mk down DOWN_STACKS="$work/network $work/legacy")
grep -q "nothing to destroy" <<<"$out" || fail "expected no-op for empty stacks, got: $out"
! grep -q " destroy" "$log" || fail "destroy called on empty stacks"
pass "empty stacks are skipped"

# 4. A deployed stack is destroyed; foundation never appears in any call.
touch "$work/legacy/.deployed"
: > "$log"
out=$(mk down DOWN_STACKS="$work/network $work/legacy")
grep -q "destroyed 1 stack" <<<"$out" || fail "expected 1 destroyed, got: $out"
grep -q -- "-chdir=$work/legacy destroy" "$log" || fail "legacy not destroyed"
! grep -q foundation "$log" || fail "foundation referenced"
pass "deployed stack destroyed, foundation untouched"

# 5. The default down list contains no persistent stack.
defaults=$(make -s -C "$repo" -pn down 2>/dev/null | sed -n 's/^DOWN_STACKS ?*= //p' | head -1)
[[ -n "$defaults" ]] || fail "could not read the default DOWN_STACKS"
! grep -Eq 'foundation|bootstrap' <<<"$defaults" || fail "default DOWN_STACKS includes a persistent stack"
pass "default down list excludes persistent stacks"
