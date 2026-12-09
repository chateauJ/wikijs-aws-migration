#!/usr/bin/env bash
# End-to-end test of the seed loader (Issue #4) against the real Wiki.js 2.5.315 in
# seed/docker-compose.local.yml, starting in setup mode like a freshly built legacy host:
#   1. `make seed` finishes setup, logs in as the admin and loads 25 pages and the logo
#   2. `make seed` again: everything unchanged; exactly 25 pages, each path once (the done-when)
#   3. with an API key (made through the API, as Administration > API Access does): one edited
#      page is updated and the other 24 are left alone
# Needs Docker; skips without it unless REQUIRE_DOCKER=1 (CI sets it). About 1-2 minutes.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
if ! docker info >/dev/null 2>&1; then
  [ "${REQUIRE_DOCKER:-0}" = 1 ] && { echo "FAIL: Docker is required (REQUIRE_DOCKER=1)" >&2; exit 1; }
  echo "SKIP: seed_local_test needs Docker"
  exit 0
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/seed-local-test.XXXXXX")
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
export SEED_ENV_FILE=$work/local.env SEED_PROJECT=wikijs-seed-test-$$ SEED_PORT=$port
url=http://localhost:$port
cleanup() { "$repo/seed/local.sh" down >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
expect() { grep -qF -- "$2" <<<"$1" || fail "expected '$2' in: $1"; }
psql() { docker compose -p "$SEED_PROJECT" --env-file "$SEED_ENV_FILE" -f "$repo/seed/docker-compose.local.yml" \
  exec -T db psql -U wikijs -d wiki -X -A -t -c "$1"; }

"$repo/seed/local.sh" up >"$work/up.log" 2>&1 || { cat "$work/up.log" >&2; fail "seed/local.sh up failed"; }
mode=$(python3 -c 'import os, sys; print(format(os.stat(sys.argv[1]).st_mode & 0o777, "o"))' "$SEED_ENV_FILE") # BSD and GNU stat differ
[ "$mode" = 600 ] || fail "the env file has mode $mode, not 600"

# 1. Fresh Wiki.js in setup mode.
out=$(make -s -C "$repo" seed WIKI_URL="$url" 2>&1) || fail "first seed failed: $out"
expect "$out" "(admin login; finished the setup wizard first)"
expect "$out" "assets: 1 uploaded, 0 unchanged"
expect "$out" "pages: 25 created, 0 updated, 0 unchanged; all 25 seed paths present once; the wiki has 25 pages"
pass "first run finishes setup and creates 25 pages and 1 asset"

# 2. Idempotent.
out=$(make -s -C "$repo" seed WIKI_URL="$url" 2>&1) || fail "second seed failed: $out"
expect "$out" "(admin login)"
expect "$out" "assets: 0 uploaded, 1 unchanged"
expect "$out" "pages: 0 created, 0 updated, 25 unchanged; all 25 seed paths present once; the wiki has 25 pages"
[ "$(psql 'SELECT count(*), count(DISTINCT path) FROM pages')" = "25|25" ] || fail "pages table: $(psql 'SELECT count(*), count(DISTINCT path) FROM pages')"
[ "$(psql 'SELECT count(*) FROM "pageHistory"')" = 0 ] || fail "the rerun wrote page history"
size=$(wc -c <"$repo/seed/assets/techhealth-logo.png" | tr -d ' ')
[ "$(psql 'SELECT count(*), max(length(d.data)) FROM assets a JOIN "assetData" d USING (id)')" = "1|$size" ] \
  || fail "assets: $(psql 'SELECT count(*), max(length(d.data)) FROM assets a JOIN "assetData" d USING (id)')"
curl -sf "$url/techhealth-logo.png" -o "$work/logo.png" && cmp -s "$work/logo.png" "$repo/seed/assets/techhealth-logo.png" \
  || fail "the logo is not served back unchanged"
pass "second run changes nothing: exactly 25 pages, 25 distinct paths, no history, 1 asset served intact"

# 3. API key path, with one page edited.
key=$(set -a; . "$SEED_ENV_FILE"; set +a; node -e '
const url = process.argv[1]
const gql = async (query, variables, token) => {
  const res = await fetch(`${url}/graphql`, { method: "POST",
    headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify({ query, variables }) })
  const out = await res.json()
  if (out.errors) throw new Error(JSON.stringify(out.errors))
  return out.data
}
;(async () => {
  const jwt = (await gql(`mutation ($u: String!, $p: String!) { authentication {
    login(username: $u, password: $p, strategy: "local") { jwt } } }`,
    { u: process.env.WIKI_ADMIN_EMAIL, p: process.env.WIKI_ADMIN_PASSWORD })).authentication.login.jwt
  await gql("mutation { authentication { setApiState(enabled: true) { responseResult { succeeded } } } }", {}, jwt)
  const made = (await gql(`mutation { authentication { createApiKey(name: "seed-test", expiration: "1d",
    fullAccess: true) { key responseResult { message } } } }`, {}, jwt)).authentication.createApiKey
  if (!made.key) throw new Error(made.responseResult.message)
  console.log(made.key)
})().catch((err) => { console.error(err.message); process.exit(1) })' "$url") || fail "could not create an API key"

cp -R "$repo/seed" "$work/seed"
page=$work/seed/pages/on-call/escalation-paths.md
printf '\nLast reviewed by the Engineering Manager.\n' >> "$page"
out=$(WIKI_API_KEY=$key SEED_DIR=$work/seed make -s -C "$repo" seed WIKI_URL="$url" 2>&1) || fail "API key seed failed: $out"
expect "$out" "(API key)"
expect "$out" "pages: 0 created, 1 updated, 24 unchanged; all 25 seed paths present once; the wiki has 25 pages"
[ "$(psql "SELECT count(*) FROM pages WHERE path = 'on-call/escalation-paths' AND content LIKE '%Last reviewed by the Engineering Manager.%'")" = 1 ] \
  || fail "the edited page was not updated"
[ "$(psql 'SELECT count(*), count(DISTINCT path) FROM pages')" = "25|25" ] || fail "the API key run changed the page count"
pass "with an API key, one edited page is updated and 24 are left alone"
