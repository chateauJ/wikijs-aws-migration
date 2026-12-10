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
# Wiki.js 2 reads a first segment of two letters (or xx-yy) as a locale, so /it/runbooks/x is
# page runbooks/x in locale it, a 404: such a page gets its explicit locale, /en/it/runbooks/x.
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
                p = m.group(1)
                pages.append(("/en/" if re.fullmatch(r"[a-z]{2}(-[a-z]{2})?", p.split("/")[0], re.I) else "/") + p)
assets = os.path.join(d, "assets")
files = sorted(f for f in os.listdir(assets) if not f.startswith(".")) if os.path.isdir(assets) else []
if pages:
    print("\n".join(["/"] + sorted(set(pages)) + ["/" + f for f in files]))
PY
}
