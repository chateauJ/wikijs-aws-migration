# Shared helpers for the scripts that talk to AWS (sourced, not run).

# field <json> <python expression on `d`>: prints the value; lists print comma-joined and
# None prints nothing. `json` is in scope for the expression.
field() {
  python3 -c '
import json, sys
d = json.loads(sys.argv[1])
v = eval(sys.argv[2], {"json": json, "d": d})  # globals: comprehensions see d on any Python 3
print(",".join(map(str, v)) if isinstance(v, list) else ("" if v is None else v))
' "$1" "$2"
}

# elapsed <ISO time> <ISO time>: seconds from the first to the second, to 0.01 s; prints
# nothing if either is empty.
elapsed() {
  python3 -c '
import sys
from datetime import datetime
a, b = sys.argv[1:3]
if a and b:
    print(f"{(datetime.fromisoformat(b) - datetime.fromisoformat(a)).total_seconds():.2f}")
' "$1" "$2"
}

# now: this machine's UTC time to the millisecond, ISO 8601 with a Z (the probe, the cutover
# timeline and the rollback all stamp with it, so their times compare).
now() {
  python3 -c 'from datetime import datetime, timezone; print(datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z"))'
}

# stamp <timeline file> <event> [detail...]: appends "<now> <event> <detail>" to the file and
# prints the line (the cutover timeline, #10).
stamp() {
  local file=$1 t; shift
  t=$(now)
  echo "$t $*" >> "$file"
  echo "$t $*"
}

# backend: reads an HTTP response's headers on stdin and prints who answered, for the cutover
# (#10): `cloudfront` (Via ... (CloudFront) or X-Amz-Cf-Id: the target), `caddy` (legacy: Caddy
# 2.11 sends `Via: 1.1 Caddy` and no Server header; Server: Caddy counts too) or `other`.
backend() {
  python3 -c '
import sys
h = [l.strip().lower() for l in sys.stdin if ":" in l]
if any(l.startswith("x-amz-cf-id:") or (l.startswith("via:") and "(cloudfront)" in l) for l in h):
    print("cloudfront")
elif any((l.startswith("server:") or l.startswith("via:")) and "caddy" in l for l in h):
    print("caddy")
else:
    print("other")'
}

# ca_bundle <file>: writes this machine's CA roots plus Let's Encrypt's staging roots to
# <file>, so one client trusts legacy on either ACME CA and CloudFront too. CA_ROOTS overrides
# where the system roots are read from.
ca_bundle() {
  local roots=${CA_ROOTS:-}
  if [ -z "$roots" ]; then
    for f in /etc/ssl/cert.pem /etc/ssl/certs/ca-certificates.crt; do [ -f "$f" ] && { roots=$f; break; }; done
  fi
  [ -n "$roots" ] || { echo "ca_bundle: no system CA roots found; set CA_ROOTS" >&2; return 1; }
  cat "$roots" "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/seed/letsencrypt-staging-roots.pem" > "$1"
}

# seed_paths <seed dir>: the site paths the seed (#4) creates, one per line: /, each page's
# front-matter `path:` (sorted), then each asset under assets/ (uploaded to the root folder).
# Page paths are served as they are: seed/load.js refuses paths Wiki.js would not (#31).
seed_paths() {
  python3 - "$1" <<'PY'
import os, re, sys
d = sys.argv[1]
pages = []
for root, _, files in os.walk(os.path.join(d, "pages")):
    for f in files:
        if f.endswith(".md"):
            front = open(os.path.join(root, f), encoding="utf-8").read().split("---", 2)
            m = re.search(r"^path:\s*['\"]?([^'\"\s]+)", front[1] if len(front) == 3 else "", re.M)
            if m:
                pages.append("/" + m.group(1))
assets = os.path.join(d, "assets")
files = sorted(f for f in os.listdir(assets) if not f.startswith(".")) if os.path.isdir(assets) else []
if pages:
    print("\n".join(["/"] + sorted(set(pages)) + ["/" + f for f in files]))
PY
}

# utc <ISO time>: the same instant as `now` prints it (UTC, milliseconds, Z), e.g. for the
# AWS CLI's local-offset timestamps; prints nothing for an empty argument.
utc() {
  python3 -c '
import sys
from datetime import datetime, timezone
if sys.argv[1]:
    print(datetime.fromisoformat(sys.argv[1]).astimezone(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z"))
' "$1"
}

# ipv4 <host>: one IPv4 address of <host>, for clients that pin where they connect
# (seed/load.js WIKI_CONNECT_IP) while keeping the site's name for TLS and Host.
ipv4() {
  python3 -c 'import socket, sys; print(socket.getaddrinfo(sys.argv[1], 443, socket.AF_INET, socket.SOCK_STREAM)[0][4][0])' "$1"
}

# last_event <log> <event>: the last line of a `stamp` log with that event, or nothing.
last_event() {
  awk -v e="$2" '$2 == e {l = $0} END {if (l != "") print l}' "$1" 2>/dev/null || true
}

# require_dms_stopped <who>: fails unless no CDC can run: the dms layer ($DMS_DIR) is not up, or
# its task is stopped, failed or was never started (ready). The restore drill (#22) replaces RDS,
# which would break a running task (ADR-001 Amendment 2, step 1). Uses TF, AWS, REGION, DMS_DIR.
require_dms_stopped() {
  local task status
  task=$("$TF" -chdir="$DMS_DIR" output -raw replication_task_arn 2>/dev/null) ||
    { echo "$1: the dms layer is not up, so no CDC runs"; return 0; }
  status=$("$AWS" dms describe-replication-tasks --region "$REGION" \
    --filters "Name=replication-task-arn,Values=$task" --query 'ReplicationTasks[0].Status' --output text)
  case "$status" in
    stopped|failed|ready) echo "$1: the DMS task is $status, so no CDC runs" ;;
    *) echo "$1: the DMS task is $status: end CDC first (make migrate-stop, or make cutover)" >&2; return 1 ;;
  esac
}
