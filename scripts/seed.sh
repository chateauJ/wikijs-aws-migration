#!/usr/bin/env bash
# `make seed` (Issue #4): load seed/pages and seed/assets into a Wiki.js with seed/load.js.
# Idempotent: a second run reports every page unchanged.
#   WIKI_URL unset: the legacy site (#3), as `make legacy-up` does at its end. From the legacy
#     stack: the site URL, the host's public IP (requests go straight to it, as in
#     legacy-wait.sh, so a cached NXDOMAIN or the `aws` weighted record can't answer instead) and
#     the admin login's secret. A freshly built host gets its setup wizard finished with that
#     login. The certificate is verified; staging ones against seed/letsencrypt-staging-roots.pem.
#   WIKI_URL set: credentials from the environment (WIKI_API_KEY, or WIKI_ADMIN_EMAIL and
#     WIKI_ADMIN_PASSWORD), or else from seed/.local.env, which `make seed-local-up` writes.
# Optional: TF, AWS, NODE (binaries, for tests), LEGACY (stack dir), SEED_ENV_FILE.
set -euo pipefail

TF=${TF:-terraform}
AWS=${AWS:-aws}
NODE=${NODE:-node}
LEGACY=${LEGACY:-infra/legacy}
repo=$(cd "$(dirname "$0")/.." && pwd)
ENV_FILE=${SEED_ENV_FILE:-$repo/seed/.local.env}

die() { echo "seed: $*" >&2; exit 1; }
json() { python3 -c 'import json, sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }

if [ -z "${WIKI_URL:-}" ]; then
  url=$("$TF" -chdir="$LEGACY" output -raw site_url 2>/dev/null) ||
    die "legacy is not up (no site_url output): run 'make legacy-up', or give WIKI_URL=http://localhost:3000"
  ip=$("$TF" -chdir="$LEGACY" output -raw public_ip)
  arn=$("$TF" -chdir="$LEGACY" output -raw admin_secret_arn)
  secret=$("$AWS" secretsmanager get-secret-value --secret-id "$arn" --query SecretString --output text) ||
    die "could not read the admin login ($arn)"
  email=$(json username <<<"$secret")
  password=$(json password <<<"$secret")
  unset WIKI_API_KEY
  export WIKI_URL=$url WIKI_CONNECT_IP=$ip WIKI_CA_FILE=$repo/seed/letsencrypt-staging-roots.pem
  export WIKI_ADMIN_EMAIL=$email WIKI_ADMIN_PASSWORD=$password
elif [ -z "${WIKI_API_KEY:-}" ] && [ -z "${WIKI_ADMIN_EMAIL:-}" ] && [ -f "$ENV_FILE" ]; then
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

exec "$NODE" "$repo/seed/load.js"
