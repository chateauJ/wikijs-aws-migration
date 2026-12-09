#!/usr/bin/env bash
# Tests for `make down`: it must never touch foundation/bootstrap and must be a
# no-op when no per-session stack has resources. Uses a fake terraform binary,
# so it makes no AWS calls.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/make-down-test.XXXXXX")

cleanup() {
  rm -f "$work/terraform" "$work/aws" "$work/tf.log" \
        "$work/legacy/main.tf" "$work/legacy/.deployed" "$work/network/main.tf" \
        "$work/target/data/main.tf" "$work/target/data/.deployed" \
        "$work/target/dms/main.tf" "$work/target/dms/.deployed"
  rmdir "$work/legacy" "$work/network" "$work/target/data" "$work/target/dms" "$work/target" "$work" 2>/dev/null || true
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

# Fake aws for the task-definition cleanup. Like the real API, --family-prefix matches the
# family exactly: one INACTIVE revision per family; calls go to the same log.
fake_aws="$work/aws"
cat > "$fake_aws" <<'FAKE'
#!/usr/bin/env bash
echo "aws $*" >> "$TF_LOG_FILE"
if [[ "$*" == *"list-task-definitions"* ]]; then
  fam=$(sed -n 's/.*--family-prefix \([^ ]*\).*/\1/p' <<<"$*")
  printf 'arn:aws:ecs:us-west-2:1:task-definition/%s:1\n' "$fam"
fi
exit 0
FAKE
chmod +x "$fake_aws"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
mk() { make -s -C "$repo" TF="$fake_tf" AWS="$fake_aws" "$@" 2>&1; }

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
! grep -q "^aws " "$log" || fail "task definitions touched though no compute/data stack was destroyed"
pass "deployed stack destroyed, foundation untouched"

# 5. The default down list contains no persistent stack.
defaults=$(make -s -C "$repo" -pn down 2>/dev/null | sed -n 's/^DOWN_STACKS ?*= //p' | head -1)
[[ -n "$defaults" ]] || fail "could not read the default DOWN_STACKS"
! grep -Eq 'foundation|bootstrap' <<<"$defaults" || fail "default DOWN_STACKS includes a persistent stack"
pass "default down list excludes persistent stacks"

# 6. Data stack, default: destroyed with no snapshot step (ADR-001: no overnight snapshots).
mkdir -p "$work/target/data"
touch "$work/target/data/main.tf" "$work/target/data/.deployed"
: > "$log"
out=$(mk down DOWN_STACKS="$work/target/data")
grep -q -- "-chdir=$work/target/data destroy" "$log" || fail "data stack not destroyed"
! grep -q "final_snapshot" "$log" || fail "snapshot requested without SNAPSHOT=1"
pass "data stack destroyed without a final snapshot by default"

# 7. SNAPSHOT=1: final_snapshot is applied to the DB before the destroy.
: > "$log"
out=$(mk down DOWN_STACKS="$work/target/data" SNAPSHOT=1)
grep -q "final snapshot wikijs-final-" <<<"$out" || fail "no snapshot message, got: $out"
apply_line=$(grep -n -- "apply .*-target=aws_db_instance.main -var final_snapshot=true -var snapshot_suffix=[0-9]\{12\}" "$log" | cut -d: -f1)
destroy_line=$(grep -n -- "-chdir=$work/target/data destroy" "$log" | cut -d: -f1)
[[ -n "$apply_line" && -n "$destroy_line" && "$apply_line" -lt "$destroy_line" ]] \
  || fail "SNAPSHOT=1 must apply final_snapshot before destroy; log: $(cat "$log")"
pass "SNAPSHOT=1 sets a timestamped final snapshot before destroy"

# 8. After a data (or compute) destroy, the INACTIVE wikijs task definitions are deleted.
: > "$log"
out=$(mk down DOWN_STACKS="$work/target/data")
grep -q "deleting 3 inactive wikijs task definition" <<<"$out" || fail "no cleanup message, got: $out"
for fam in wikijs wikijs-db-bootstrap wikijs-migrate; do
  grep -q "^aws ecs list-task-definitions --status INACTIVE --family-prefix $fam " "$log" || fail "did not list INACTIVE $fam revisions"
done
grep -q "^aws ecs delete-task-definitions .*--task-definitions arn:aws:ecs:us-west-2:1:task-definition/wikijs:1 arn:aws:ecs:us-west-2:1:task-definition/wikijs-db-bootstrap:1 arn:aws:ecs:us-west-2:1:task-definition/wikijs-migrate:1" "$log" \
  || fail "delete call: $(grep '^aws' "$log")"
destroy_line=$(grep -n -- "-chdir=$work/target/data destroy" "$log" | cut -d: -f1)
list_line=$(grep -n "list-task-definitions" "$log" | head -1 | cut -d: -f1)
[[ "$destroy_line" -lt "$list_line" ]] || fail "cleanup must run after the destroy"
pass "inactive task definitions deleted after the data/compute destroy"

# 9. Destroying only the dms stack (it owns the wikijs-migrate family) also purges them.
mkdir -p "$work/target/dms"
touch "$work/target/dms/main.tf" "$work/target/dms/.deployed"
: > "$log"
out=$(mk down DOWN_STACKS="$work/target/dms")
grep -q -- "-chdir=$work/target/dms destroy" "$log" || fail "dms stack not destroyed"
grep -q "^aws ecs list-task-definitions --status INACTIVE --family-prefix wikijs-migrate " "$log" \
  || fail "dms destroy did not purge wikijs-migrate revisions: $(grep '^aws' "$log" || true)"
pass "a dms destroy purges the inactive wikijs-migrate task definitions"
