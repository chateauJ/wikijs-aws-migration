#!/usr/bin/env bash
# Tests for `make seed` (scripts/seed.sh, Issue #4): where the URL, the address and the login
# come from, for legacy and for a local Wiki.js, and that `make legacy-up` seeds at its end.
# Fake terraform, aws and node: no AWS calls, no Wiki.js. tests/seed_local_test.sh runs the real one.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/seed-script-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# terraform: legacy outputs, unless $work/legacy-down exists (then: no outputs, like a destroyed stack).
cat > "$work/terraform" <<'EOF'
#!/usr/bin/env bash
echo "terraform $*" >> "$LOG"
[ -e "$WORK/legacy-down" ] && { echo "No outputs found" >&2; exit 1; }
case "$*" in
  *"output -raw site_url") printf 'https://wiki.chaujason.dev' ;;
  *"output -raw public_ip") printf '198.51.100.10' ;;
  *"output -raw admin_secret_arn") printf 'arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/wiki/admin-AbC' ;;
  *) exit 1 ;;
esac
EOF
# aws: the admin secret.
cat > "$work/aws" <<'EOF'
#!/usr/bin/env bash
echo "aws $*" >> "$LOG"
echo '{"username": "admin@techhealth.example", "password": "fake-test-only"}'
EOF
# node: records what seed/load.js would have been given.
cat > "$work/node" <<'EOF'
#!/usr/bin/env bash
{ echo "args=$*"
  for v in WIKI_URL WIKI_CONNECT_IP WIKI_CA_FILE WIKI_ADMIN_EMAIL WIKI_ADMIN_PASSWORD WIKI_API_KEY; do
    echo "$v=${!v-<unset>}"
  done; } > "$WORK/node.env"
EOF
chmod +x "$work/terraform" "$work/aws" "$work/node"
export LOG=$work/log WORK=$work NODE=$work/node SEED_ENV_FILE=$work/local.env
seed() { TF=$work/terraform AWS=$work/aws "$repo/scripts/seed.sh"; }
env_of() { grep "^$1=" "$work/node.env" | cut -d= -f2-; }
reset() { rm -f "$work/log" "$work/node.env" "$work/legacy-down" "$work/local.env"; touch "$work/log"; }

# 1. No WIKI_URL: legacy, by its pinned IP, staging roots trusted, admin login from its secret.
reset
WIKI_URL='' WIKI_API_KEY=stale-key seed >/dev/null || fail "legacy seed failed"
[ "$(env_of args)" = "$repo/seed/load.js" ] || fail "node args: $(env_of args)"
[ "$(env_of WIKI_URL)" = https://wiki.chaujason.dev ] || fail "WIKI_URL: $(env_of WIKI_URL)"
[ "$(env_of WIKI_CONNECT_IP)" = 198.51.100.10 ] || fail "WIKI_CONNECT_IP: $(env_of WIKI_CONNECT_IP)"
[ "$(env_of WIKI_CA_FILE)" = "$repo/seed/letsencrypt-staging-roots.pem" ] || fail "WIKI_CA_FILE: $(env_of WIKI_CA_FILE)"
[ "$(env_of WIKI_ADMIN_EMAIL)" = admin@techhealth.example ] || fail "admin email: $(env_of WIKI_ADMIN_EMAIL)"
[ "$(env_of WIKI_ADMIN_PASSWORD)" = fake-test-only ] || fail "admin password not passed on"
[ "$(env_of WIKI_API_KEY)" = '<unset>' ] || fail "a caller's API key must not be sent to legacy"
grep -q "^aws secretsmanager get-secret-value --secret-id arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/wiki/admin-AbC " "$work/log" \
  || fail "secret not read by its output ARN: $(cat "$work/log")"
grep -q -- "-chdir=infra/legacy output" "$work/log" || fail "outputs not read from infra/legacy"
pass "legacy: URL, pinned IP, staging roots and the admin login come from the legacy stack"

# 2. Legacy not up: a clear message, and nothing is run.
reset
touch "$work/legacy-down"
if out=$(WIKI_URL='' seed 2>&1); then fail "seeding a missing legacy succeeded"; fi
grep -q "legacy is not up (no site_url output): run 'make legacy-up'" <<<"$out" || fail "message: $out"
[ ! -e "$work/node.env" ] || fail "the loader ran without legacy"
! grep -q '^aws' "$work/log" || fail "the secret was read without legacy"
pass "legacy not up: says so and runs nothing"

# 3. WIKI_URL with no login given: the local stack's generated login (seed/local.sh up).
reset
printf 'SEED_PORT=3000\nSEED_DB_PASSWORD=x\nWIKI_ADMIN_EMAIL=admin@techhealth.example\nWIKI_ADMIN_PASSWORD=local-only\n' > "$work/local.env"
WIKI_URL=http://localhost:3000 seed >/dev/null || fail "local seed failed"
[ "$(env_of WIKI_URL)" = http://localhost:3000 ] || fail "WIKI_URL: $(env_of WIKI_URL)"
[ "$(env_of WIKI_ADMIN_PASSWORD)" = local-only ] || fail "the local login was not used"
[ "$(env_of WIKI_CONNECT_IP)" = '<unset>' ] && [ "$(env_of WIKI_CA_FILE)" = '<unset>' ] || fail "legacy-only settings leaked into a local run"
[ ! -s "$work/log" ] || fail "terraform or aws called for a local run: $(cat "$work/log")"
pass "WIKI_URL: the local stack's login, no terraform or aws"

# 4. WIKI_URL with an API key: used as given; the local login file is not read.
reset
printf 'WIKI_ADMIN_EMAIL=admin@techhealth.example\nWIKI_ADMIN_PASSWORD=local-only\n' > "$work/local.env"
WIKI_URL=https://wiki.example.test WIKI_API_KEY=key-123 seed >/dev/null || fail "API key seed failed"
[ "$(env_of WIKI_API_KEY)" = key-123 ] && [ "$(env_of WIKI_ADMIN_PASSWORD)" = '<unset>' ] \
  || fail "API key run: key=$(env_of WIKI_API_KEY) password=$(env_of WIKI_ADMIN_PASSWORD)"
pass "WIKI_URL + WIKI_API_KEY: the key is used as given"

# 5. The make targets: `make seed` reaches the script; `make legacy-up` seeds legacy after the
#    TLS wait, unless SEED=0. (make -n prints recipes and runs only the nested $(MAKE).)
reset
out=$(make -s -C "$repo" seed TF="$work/terraform" AWS="$work/aws" WIKI_URL= 2>&1) || fail "make seed: $out"
[ "$(env_of WIKI_URL)" = https://wiki.chaujason.dev ] || fail "make seed did not seed legacy"
dry=$(make -n -C "$repo" legacy-up TF=false AWS=false 2>&1)
wait_line=$(grep -n 'scripts/legacy-wait.sh' <<<"$dry" | head -1 | cut -d: -f1)
seed_line=$(grep -n 'WIKI_URL="" ./scripts/seed.sh' <<<"$dry" | head -1 | cut -d: -f1)
[ -n "$wait_line" ] && [ -n "$seed_line" ] && [ "$wait_line" -lt "$seed_line" ] || fail "legacy-up must seed legacy after the wait: $dry"
dry=$(make -n -C "$repo" legacy-up TF=false AWS=false SEED=0 2>&1)
! grep -q 'scripts/seed.sh' <<<"$dry" || fail "SEED=0 still seeds"
grep -q "SEED=0: the site is still in setup mode" <<<"$dry" || fail "SEED=0 gives no warning"
pass "make seed runs the script; legacy-up seeds after the TLS wait, SEED=0 skips with a warning"
