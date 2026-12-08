#!/usr/bin/env bash
# Issue #7 spike: does the pinned Wiki.js run with no egress, TLS-verified Postgres and HA mode?
# Needs Docker (e.g. Colima). Local only, no AWS. Results: docs/notes/wikijs-spike.md.
#   ./scripts/wikijs-spike/run.sh            (WIKI_TAG defaults to the pinned tag)
set -euo pipefail
cd "$(dirname "$0")"

export WIKI_TAG="${WIKI_TAG:-2.5.315}"
# Under $HOME: Colima (and Docker Desktop) share the home folder with the VM, not /var/folders.
mkdir -p "$HOME/.cache"; WORK=$(mktemp -d "$HOME/.cache/wikijs-spike.XXXXXX")
export CERTS_DIR="$WORK"
dc() { docker compose "$@"; }
probe() { dc run --rm -T probe "$@"; }
step() { printf '\n== %s\n' "$*"; }
cleanup() { [ "${SPIKE_KEEP:-0}" = 1 ] && { echo "SPIKE_KEEP=1: left running; certs in $WORK"; return; }; dc --profile tools down -v --remove-orphans >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT
dc --profile tools down -v --remove-orphans >/dev/null 2>&1 || true   # leftovers of an earlier run

step "certs: a private CA and a server cert for host 'db' (plus an unrelated CA)"
for ca in ca wrong-ca; do
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=spike $ca" \
    -keyout "$WORK/$ca.key" -out "$WORK/$ca.crt" 2>/dev/null
done
openssl req -newkey rsa:2048 -nodes -subj "/CN=db" -keyout "$WORK/server.key" -out "$WORK/server.csr" 2>/dev/null
printf 'subjectAltName=DNS:db\n' > "$WORK/san.ext"
openssl x509 -req -in "$WORK/server.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
  -days 2 -extfile "$WORK/san.ext" -out "$WORK/server.crt" 2>/dev/null
printf 'local all all trust\nhostssl all all all scram-sha-256\n' > "$WORK/pg_hba.conf"
chmod 644 "$WORK"/*
body() { grep -v -- '-----' "$1" | tr -d '\n'; }   # DB_SSL_CA format: base64 body only
export DB_SSL_CA; DB_SSL_CA=$(body "$WORK/ca.crt")

step "start Postgres 16 (TLS only) and the egress sink"
dc up -d --wait db sink

step "egress from the spike network (all must be blocked)"
probe egress

step "db-bootstrap with the WRONG CA (must fail: certificate verification)"
if BOOTSTRAP_CA=$(body "$WORK/wrong-ca.crt") dc run --rm -T bootstrap; then
  echo "FAIL: bootstrap connected without verifying the server certificate"; exit 1
fi

step "db-bootstrap, first run (creates role wikijs)"
dc run --rm -T bootstrap
step "db-bootstrap, second run (idempotent: role_created false)"
dc run --rm -T bootstrap

step "wiki1 first boot on an empty DB: setup mode"
t0=$(date +%s)
dc up -d wiki1
sleep 20
probe status wiki1
probe setup wiki1
probe wait wiki1 120
echo "wiki1 ready $(( $(date +%s) - t0 ))s after start (includes the 20s pause)"

step "wiki2 joins (HA_ACTIVE=${HA_ACTIVE:-true})"
t0=$(date +%s)
dc up -d wiki2
probe wait wiki2 120
echo "wiki2 healthy $(( $(date +%s) - t0 ))s after start"

step "HA: edit on wiki1, read on wiki2 (and the reverse)"
expect() { local out; out=$(probe "${@:2}"); echo "$out"; grep -q "$1" <<<"$out" || { echo "FAIL: expected $1"; exit 1; }; }
expect '"reader_fresh":true' ha wiki1 wiki2
expect '"reader_fresh":true' ha wiki2 wiki1
dc logs wiki1 wiki2 | grep 'Received event' | sed 's/^.*\(Received event [a-zA-Z]*\).*$/\1/' | sort | uniq -c

step "memory and CPU at idle"
docker stats --no-stream --format '{{.Name}} {{.MemUsage}} {{.CPUPerc}}' wikijs-spike-wiki1-1 wikijs-spike-wiki2-1

step "outbound jobs while online mode is on (they must fail without crashing)"
dc logs wiki1 | grep -E 'Graph endpoint|fetch failed' || true

step "offline mode: settings row offline={v:true}, restart both"
dc exec -T db psql -qU postgres -d wiki -c \
  "INSERT INTO settings (key, value, \"updatedAt\") VALUES ('offline', '{\"v\": true}', now())
   ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value"
dc restart wiki1 wiki2
probe wait wiki1 120
probe wait wiki2 120
dc logs --since 2m wiki1 | grep -E 'Skipping job' || { echo "FAIL: offline mode not applied"; exit 1; }

step "control: HA off, edit on wiki1, read on wiki2 (expect stale)"
HA_ACTIVE=false dc up -d --force-recreate wiki1 wiki2
probe wait wiki1 120
probe wait wiki2 120
expect '"reader_fresh":false' ha wiki1 wiki2

step "done: all checks passed"
