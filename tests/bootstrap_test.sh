#!/usr/bin/env bash
# Tests for `make bootstrap` / `make backend`: skip when the state bucket exists, otherwise
# apply with a temporary local backend and migrate the state into S3. Uses fake aws and
# terraform binaries, so it makes no AWS calls.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bootstrap-test.XXXXXX")
boot="$work/bootstrap"

cleanup() {
  rm -f "$work/terraform" "$work/aws" "$work/tf.log" "$work/backend.hcl" \
        "$boot/terraform.tfstate" "$boot/local_backend_override.tf"
  rmdir "$boot" "$work" 2>/dev/null || true
}
trap cleanup EXIT
mkdir -p "$boot"

cat > "$work/aws" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  "sts get-caller-identity"*) echo "111122223333" ;;
  "s3api head-bucket"*) [[ "$FAKE_BUCKET_EXISTS" == 1 ]] ;;
  *) echo "unexpected aws call: $*" >&2; exit 2 ;;
esac
FAKE

cat > "$work/terraform" <<'FAKE'
#!/usr/bin/env bash
dir=${1#-chdir=}
override="$dir/local_backend_override.tf"
note=""; [[ -f "$override" ]] && note=" [override]"
echo "$*$note" >> "$TF_LOG_FILE"
[[ "$*" == *" apply"* && "$FAKE_APPLY_FAIL" == 1 ]] && exit 1
exit 0
FAKE
chmod +x "$work/aws" "$work/terraform"

export TF_LOG_FILE="$work/tf.log"
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
mk() {
  : > "$TF_LOG_FILE"
  make -s -C "$repo" TF="$work/terraform" AWS="$work/aws" \
    BOOTSTRAP="$boot" BACKEND="$work/backend.hcl" "$@" 2>&1
}

# 1. Bucket exists and no leftover local state: nothing to do.
export FAKE_BUCKET_EXISTS=1 FAKE_APPLY_FAIL=0
out=$(mk bootstrap)
grep -q "already exists" <<<"$out" || fail "expected skip, got: $out"
[[ ! -s "$TF_LOG_FILE" ]] || fail "terraform called although the bucket exists"
pass "existing bucket is a no-op"

# 2. Fresh account: apply on the local override, then migrate into S3, then drop the override.
export FAKE_BUCKET_EXISTS=0
out=$(mk bootstrap) || fail "bootstrap failed: $out"
grep -q "init -input=false -reconfigure \[override\]" "$TF_LOG_FILE" || fail "init did not use the local override"
grep -q " apply \[override\]" "$TF_LOG_FILE" || fail "apply did not use the local override"
grep -E -q "init -input=false -migrate-state -force-copy -backend-config=$work/backend.hcl$" "$TF_LOG_FILE" \
  || fail "state was not migrated (or the override was still present)"
[[ ! -f "$boot/local_backend_override.tf" ]] || fail "override left behind"
grep -q 'bucket = "wikijs-aws-migration-tfstate-111122223333"' "$work/backend.hcl" || fail "backend.hcl has the wrong bucket"
pass "fresh account applies locally, then migrates to S3"

# 3. Apply fails: no migration, override removed, non-zero exit.
export FAKE_APPLY_FAIL=1
if out=$(mk bootstrap); then fail "bootstrap succeeded despite a failed apply"; fi
! grep -q "migrate-state" "$TF_LOG_FILE" || fail "migrated after a failed apply"
[[ ! -f "$boot/local_backend_override.tf" ]] || fail "override left behind after failure"
pass "failed apply stops before migrating"

# 4. Bucket exists but an earlier run left local state: resume and migrate.
export FAKE_BUCKET_EXISTS=1 FAKE_APPLY_FAIL=0
echo '{"version": 4}' > "$boot/terraform.tfstate"
out=$(mk bootstrap) || fail "resume failed: $out"
grep -q "migrate-state" "$TF_LOG_FILE" || fail "leftover local state was not migrated"
pass "leftover local state is resumed"

# 5. backend writes the bucket derived from the account, without reading bootstrap outputs.
: > "$boot/terraform.tfstate"   # empty, as terraform leaves it after migrating
rm -f "$work/backend.hcl"
out=$(mk backend) || fail "backend failed: $out"
grep -q 'bucket = "wikijs-aws-migration-tfstate-111122223333"' "$work/backend.hcl" || fail "backend.hcl wrong"
grep -q 'region = "us-west-2"' "$work/backend.hcl" || fail "backend.hcl has no region"
! grep -q "output" "$TF_LOG_FILE" || fail "backend still reads bootstrap outputs"
pass "backend derives the bucket from the account ID"

echo "bootstrap_test: all passed"
