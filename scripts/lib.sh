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
