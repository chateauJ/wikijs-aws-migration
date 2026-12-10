#!/usr/bin/env bash
# Cutover probe (#10): what one client sees of https://wiki.<domain> during the cutover.
#   probe.sh run <log>                 one GET every INTERVAL s until Ctrl-C (or COUNT requests),
#                                      appending a line per request to <log>, then the summary
#   probe.sh summary <log> [timeline]  the summary of a probe log
# A log line: <UTC time> <HTTP status, 000 = no answer> <backend> <IP> <seconds>, where backend
# is cloudfront (the target), caddy (legacy), other, or none (lib.sh `backend`). The client
# resolves the name itself on every request, as a browser would: the laptop's resolver caches
# each answer for the record's 60 s TTL, so the switch shows up when a real client's would.
# The summary reports:
#   read downtime  seconds without a 2xx/3xx answer (each outage: first failure to next answer)
#   write window   with the cutover timeline (`make cutover` writes it): from the write freeze
#                  on legacy to the first answer from the target that no legacy answer follows.
#                  Edits fail for that long (ADR-002 mode A); it is the downtime held to < 300 s.
#   data loss      with a rollback in the timeline: from the first answer from the target after
#                  the cutover to the last one before legacy is back. Writes then are lost.
# Needs (run): SITE_HOST, or URL_BASE (e.g. http://localhost:3000 for a local wiki).
# Optional: PROBE_PATH (/), INTERVAL (1), COUNT (0: until Ctrl-C), MAX_TIME (2 s per request),
#   LIMIT (300 s), CURL (binary, for tests).
set -euo pipefail

INTERVAL=${INTERVAL:-1}
COUNT=${COUNT:-0}
MAX_TIME=${MAX_TIME:-2}
LIMIT=${LIMIT:-300}
PROBE_PATH=${PROBE_PATH:-/}
CURL=${CURL:-curl}

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

summary() {
  python3 - "$1" "${2:-}" "$LIMIT" <<'PY'
import sys
from datetime import datetime

log, timeline, limit = sys.argv[1], sys.argv[2], float(sys.argv[3])
def t(s): return datetime.fromisoformat(s.replace("Z", "+00:00"))
def hms(x): return x.strftime("%H:%M:%S.%f")[:-3] + "Z"

samples = []
for line in open(log):
    f = line.split()
    if len(f) >= 3:
        samples.append((t(f[0]), int(f[1]), f[2]))
if not samples:
    sys.exit(f"probe: {log} has no requests")
up = lambda s: 200 <= s[1] < 400

print(f"probe: {len(samples)} requests, {samples[0][0].isoformat()} .. {samples[-1][0].isoformat()}")
counts = {}
for s in samples:
    k = s[2] if up(s) else "failed"
    counts[k] = counts.get(k, 0) + 1
print("probe: answers: " + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())))

outages, start = [], None
for s in samples:
    if not up(s) and start is None:
        start = s[0]
    elif up(s) and start is not None:
        outages.append((start, (s[0] - start).total_seconds(), True)); start = None
if start is not None:
    outages.append((start, (samples[-1][0] - start).total_seconds(), False))
down = sum(o[1] for o in outages)
print(f"probe: read downtime {down:.1f}s ({len(outages)} outage(s)"
      + (f", longest {max(o[1] for o in outages):.1f}s" if outages else "") + ")")
for o in outages:
    print(f"probe:   down from {hms(o[0])} for {o[1]:.1f}s" + ("" if o[2] else " (still down at the end of the log)"))

answers = [s for s in samples if up(s)]
changes = [(b, a) for a, b in zip(answers, answers[1:]) if a[2] != b[2]]
for b, a in changes:
    print(f"probe: backend change at {hms(b[0])}: {a[2]} -> {b[2]}")

events = []
if timeline:
    for line in open(timeline):
        f = line.split()
        if len(f) >= 2:
            events.append((t(f[0]), f[1]))
in_log = [e for e in events if samples[0][0] <= e[0] <= samples[-1][0]]
def last(name, before=None):
    hits = [e[0] for e in in_log if e[1] == name and (before is None or e[0] <= before)]
    return hits[-1] if hits else None

# first_for_good(backend, after): the first answer from `backend` after `after` that no answer
# from another backend follows, before `until`.
def first_for_good(backend, after, until=None):
    window = [s for s in answers if s[0] >= after and (until is None or s[0] <= until)]
    first = None
    for s in window:
        if s[2] == backend:
            first = first or s
        else:
            first = None
    return first

fail = False
freeze = last("freeze_requested")
if timeline and freeze is None:
    print(f"probe: no write freeze from {timeline} falls inside this log; no write window")
if freeze is not None:
    rollback = next((e[0] for e in in_log if e[1] == "rollback_requested" and e[0] > freeze), None)
    target = first_for_good("cloudfront", freeze, rollback)
    if target is None:
        print(f"probe: write freeze at {hms(freeze)}; the target never answered for good after it")
        fail = True
    else:
        window = (target[0] - freeze).total_seconds()
        verdict = "PASS" if window < limit else "FAIL"
        fail = window >= limit
        print(f"probe: write freeze at {hms(freeze)}, target answering for good from {hms(target[0])}")
        print(f"probe: write window {window:.1f}s (limit {limit:.0f}s): {verdict}")
        if rollback is not None:
            back = first_for_good("caddy", rollback)
            on_target = [s for s in answers if target[0] <= s[0] <= (back[0] if back else samples[-1][0]) and s[2] == "cloudfront"]
            if back is None:
                print(f"probe: rollback at {hms(rollback)}; legacy never answered for good after it")
                fail = True
            else:
                print(f"probe: rollback at {hms(rollback)}, legacy answering for good from {hms(back[0])} "
                      f"({(back[0] - rollback).total_seconds():.1f}s)")
                print(f"probe: data-loss window (this client): {hms(target[0])} .. {hms(on_target[-1][0])}, "
                      f"{(on_target[-1][0] - target[0]).total_seconds():.1f}s of answers from the target")
sys.exit(1 if fail else 0)
PY
}

case "${1:-}" in
  run)
    [ $# -eq 2 ] || { echo "usage: $0 run <log>" >&2; exit 2; }
    log=$2
    base=${URL_BASE:-https://${SITE_HOST:?set SITE_HOST or URL_BASE}}
    url="$base$PROBE_PATH"
    bundle=$(mktemp "${TMPDIR:-/tmp}/probe-ca.XXXXXX")
    trap 'rm -f "$bundle"' EXIT
    ca_bundle "$bundle"
    mkdir -p "$(dirname "$log")"
    stop=0
    trap 'stop=1' INT TERM
    echo "probe: GET $url every ${INTERVAL}s into $log (Ctrl-C ends it and prints the summary)"
    n=0 due=0
    while [ "$stop" = 0 ]; do
      # Sleep until this request is due, then stamp it, in one python3 start (no drift).
      read -r ts due < <(python3 -c 'import sys, time
from datetime import datetime, timezone
due, interval = float(sys.argv[1]), float(sys.argv[2])
time.sleep(max(0.0, due - time.time()))
e = time.time()
nxt = due + interval if due and e < due + interval else e + interval
print(datetime.fromtimestamp(e, timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z"), nxt)' \
        "$due" "$INTERVAL" 2>/dev/null) || true
      [ "$stop" = 0 ] && [ -n "${ts:-}" ] || break
      out=$("$CURL" -s -o /dev/null -D - --cacert "$bundle" --max-time "$MAX_TIME" \
        -w '\n%{http_code} %{remote_ip} %{time_total}\n' "$url" 2>/dev/null | tr -d '\r' || true)
      [ "$stop" = 0 ] || break # Ctrl-C cut this request short: it isn't a failed answer
      read -r code ip secs <<<"$(tail -1 <<<"$out")"
      code=${code:-000}
      if [ "$code" = 000 ]; then who=none; else who=$(backend <<<"$out"); fi
      line="$ts $code $who ${ip:--} ${secs:-0}"
      echo "$line" >> "$log"
      echo "$line"
      n=$((n + 1))
      [ "$COUNT" -gt 0 ] && [ "$n" -ge "$COUNT" ] && break
    done
    timeline=${TIMELINE:-$(dirname "$log")/timeline.log}
    [ -f "$timeline" ] || timeline=""
    summary "$log" "$timeline" || true
    ;;
  summary)
    [ $# -ge 2 ] || { echo "usage: $0 summary <log> [timeline]" >&2; exit 2; }
    timeline=${3:-}
    if [ -n "$timeline" ] && [ ! -f "$timeline" ]; then timeline=""; fi
    summary "$2" "$timeline"
    ;;
  *) echo "usage: $0 run <log> | summary <log> [timeline]" >&2; exit 2 ;;
esac
