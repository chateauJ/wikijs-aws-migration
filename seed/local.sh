#!/usr/bin/env bash
# Local Wiki.js for the seed loader (Issue #4), no AWS:
#   make seed-local-up; make seed WIKI_URL=http://localhost:3000 (twice: the second changes
#   nothing); make seed-local-down
# up    writes seed/.local.env (gitignored, mode 600) once, with generated passwords: the DB
#       login, and the Wiki.js admin that the first `make seed` creates when it finishes the
#       setup wizard. Starts seed/docker-compose.local.yml and waits until Wiki.js answers.
# down  removes the containers, their volumes and seed/.local.env.
# Optional: SEED_PORT (3000, used when the env file is written), SEED_ENV_FILE, SEED_PROJECT
#   (compose project, wikijs-seed), DOCKER, CURL (binaries), TIMEOUT (s, 180).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
DOCKER=${DOCKER:-docker}
CURL=${CURL:-curl}
ENV_FILE=${SEED_ENV_FILE:-$here/.local.env}
PROJECT=${SEED_PROJECT:-wikijs-seed}
TIMEOUT=${TIMEOUT:-180}

compose() { "$DOCKER" compose -p "$PROJECT" --env-file "$1" -f "$here/docker-compose.local.yml" "${@:2}"; }

case "${1:-}" in
  up)
    if [ ! -f "$ENV_FILE" ]; then
      (umask 077
       { echo "# Local-only logins for seed/docker-compose.local.yml, written by seed/local.sh. Never commit."
         echo "SEED_PORT=${SEED_PORT:-3000}"
         echo "SEED_DB_PASSWORD=$(openssl rand -hex 16)"
         echo "WIKI_ADMIN_EMAIL=admin@techhealth.example"
         echo "WIKI_ADMIN_PASSWORD=$(openssl rand -hex 16)"
       } > "$ENV_FILE")
    fi
    compose "$ENV_FILE" up -d --quiet-pull
    port=$(sed -n 's/^SEED_PORT=//p' "$ENV_FILE")
    start=$SECONDS
    until [ "$("$CURL" -s -o /dev/null -w '%{http_code}' --max-time 5 "http://localhost:$port/healthz" || true)" = 200 ]; do
      if [ $((SECONDS - start)) -ge "$TIMEOUT" ]; then
        echo "seed-local: Wiki.js did not answer on port $port after ${TIMEOUT}s" >&2
        compose "$ENV_FILE" logs --tail 20 wiki >&2
        exit 1
      fi
      sleep 2
    done
    echo "seed-local: Wiki.js is up at http://localhost:$port (logins in $ENV_FILE)."
    echo "seed-local: next: make seed WIKI_URL=http://localhost:$port"
    ;;
  down)
    # Compose needs the variables to read the file, even to remove the stack.
    if [ -f "$ENV_FILE" ]; then
      compose "$ENV_FILE" down -v --remove-orphans
    else
      SEED_DB_PASSWORD=unused compose /dev/null down -v --remove-orphans
    fi
    rm -f "$ENV_FILE"
    echo "seed-local: removed"
    ;;
  *)
    echo "usage: seed/local.sh up|down" >&2
    exit 2
    ;;
esac
