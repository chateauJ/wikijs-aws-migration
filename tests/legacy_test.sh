#!/usr/bin/env bash
# Offline checks for the legacy host (Issue #3) that terraform test can't express:
# image pins, agreement with the target layers, and the rendered user data.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
work=$(mktemp -d "${TMPDIR:-/tmp}/legacy-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
compose=legacy/docker-compose.yml
# Evaluates an expression against a stack's variable defaults. In a directory holding only
# variables.tf, console needs no init or backend, so this stays offline and touches no state.
console() { # stack-dir expression
  local d; d=$(mktemp -d "$work/console.XXXXXX")
  cp "$1/variables.tf" "$d/"
  echo "$2" | terraform -chdir="$d" console
}
tfvalue() { console "$1" "$2" | sed -e 's/^"//' -e 's/"$//' -e 's/\\"/"/g'; }

# 1. Every image is pinned by digest (the tag is only a label).
images=$(sed -nE 's/^[[:space:]]+image:[[:space:]]*//p' "$compose")
[ "$(echo "$images" | wc -l | tr -d ' ')" -eq 3 ] || fail "expected 3 images, got: $images"
while read -r img; do
  [[ "$img" =~ @sha256:[0-9a-f]{64}$ ]] || fail "image not pinned by digest: $img"
done <<< "$images"
pass "all compose images pinned by digest"

# 2. Legacy runs the same Wiki.js release as the target (Makefile pin).
tag=$(sed -nE 's/^WIKIJS_TAG[[:space:]]*\?=[[:space:]]*//p' Makefile)
digest=$(sed -nE 's/^WIKIJS_DIGEST[[:space:]]*\?=[[:space:]]*//p' Makefile)
grep -qF "image: requarks/wiki:$tag@$digest" "$compose" || fail "Wiki.js must be requarks/wiki:$tag@$digest"
pass "Wiki.js matches the target pin ($tag)"

# 3. Postgres major matches RDS (DMS between like versions).
rds_major=$(tfvalue infra/target/data 'var.postgres_major')
grep -qE "image: postgres:${rds_major}\.[0-9]+-alpine@" "$compose" || fail "legacy Postgres must be major $rds_major"
pass "Postgres major $rds_major on both sides"

# 4. The legacy SG/pg_hba admit exactly the target's data subnets (where DMS runs).
want=$(tfvalue infra/target/network 'jsonencode([for i in range(length(var.azs)) : cidrsubnet(var.vpc_cidr, 8, 20 + i)])')
got=$(tfvalue infra/legacy 'jsonencode(var.target_data_cidrs)')
[ "$want" = "$got" ] || fail "target_data_cidrs $got != network data subnets $want"
pass "target_data_cidrs match the network layer ($got)"

# 5. SSM only: no key pair and no port 22 anywhere in the stack.
if grep -nE 'key_name|(from_port|to_port)[[:space:]]*=[[:space:]]*"?22"?\b' infra/legacy/*.tf; then
  fail "legacy must not set a key pair or open port 22"
fi
pass "no key pair, no port 22"

# 6. The rendered user data is valid bash, and the embedded files survive templating intact.
expr="templatefile(\"$repo/infra/legacy/user-data.sh.tftpl\", {
  region = \"us-west-2\", site_host = \"wiki.example.test\",
  acme_ca = \"https://acme-staging-v02.api.letsencrypt.org/directory\",
  caddy_bucket = \"caddy-bucket\", wikijs_secret = \"arn:wikijs\", dms_secret = \"arn:dms\",
  compose_version = \"v0.0.0\", compose_sha256 = \"abc\",
  compose_file = file(\"$repo/legacy/docker-compose.yml\"),
  caddyfile = file(\"$repo/legacy/Caddyfile\"),
  initdb_dms = file(\"$repo/legacy/initdb/20-dms-user.sh\"),
  pg_hba = \"local all all trust\" })"
console infra/legacy "jsonencode($(echo "$expr" | tr '\n' ' '))" \
  | python3 -c 'import json,sys; print(json.loads(json.loads(sys.stdin.read())), end="")' > "$work/user-data.sh"
bash -n "$work/user-data.sh" || fail "rendered user data is not valid bash"
# Extract the compose file back out of the heredoc and compare it byte for byte.
sed -n '/^cat > \/opt\/legacy\/docker-compose.yml/,/^LEGACY_EOF$/p' "$work/user-data.sh" | sed '1d;$d' > "$work/compose.yml"
# (the heredoc adds one newline after the file's own final newline)
diff -q <(cat "$compose"; echo) "$work/compose.yml" >/dev/null || fail "compose file changed by templating"
grep -q 'WIKI_DB_PASSWORD:?' "$work/compose.yml" || fail "compose variables were interpolated"
pass "user data renders to valid bash with the compose file intact"

# 7. Shell syntax of the initdb script; compose syntax when docker compose is available.
sh -n legacy/initdb/20-dms-user.sh || fail "initdb script has a syntax error"
[ -x legacy/initdb/20-dms-user.sh ] || fail "initdb script must be executable (else the entrypoint sources it)"
if docker compose version >/dev/null 2>&1; then
  (cd legacy && WIKI_DB_PASSWORD=x DMS_PASSWORD=x SITE_HOST=x ACME_CA=x docker compose config -q) \
    || fail "docker compose config rejected $compose"
  pass "initdb script and compose file are valid"
else
  pass "initdb script is valid (docker compose not installed: compose check skipped)"
fi
