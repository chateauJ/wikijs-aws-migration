#!/usr/bin/env bash
# Fails if the seed data matches PHI-like patterns (CLAUDE.md: synthetic data only).
# Patterns: SSN (123-45-6789), MRN with a number, and a date following a DOB label.
# A missing seed dir passes (nothing to check yet).
set -euo pipefail

dir=${1:-seed}
[[ -d "$dir" ]] || { echo "seed-phi-guard: no $dir/, nothing to check"; exit 0; }

fail=0
check() { # label regex
  if hits=$(grep -rnEI -e "$2" "$dir"); then
    echo "ERROR: possible PHI ($1):" >&2; echo "$hits" >&2; fail=1
  fi
}
check "SSN"  '(^|[^0-9])[0-9]{3}-[0-9]{2}-[0-9]{4}([^0-9]|$)'
check "MRN"  '[Mm][Rr][Nn][^0-9A-Za-z]{0,3}[0-9]{5,}'
check "DOB"  '([Dd][Oo][Bb]|[Dd]ate of [Bb]irth|[Bb]irth[ _-]?[Dd]ate)[^0-9]{0,12}([0-9]{1,4}[-/.][0-9]{1,2}[-/.][0-9]{1,4})'
[[ $fail -eq 0 ]] && echo "seed-phi-guard: ok"
exit $fail
