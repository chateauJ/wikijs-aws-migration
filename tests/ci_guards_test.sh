#!/usr/bin/env bash
# Tests for scripts/ci guards. No AWS calls.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/ci-guards.XXXXXX")
trap 'rm -rf "$work"' EXIT
nat=$repo/scripts/ci/no-nat-guard.sh
phi=$repo/scripts/ci/seed-phi-guard.sh
fails=0
expect() { # name want_rc cmd...
  local name=$1 want=$2; shift 2
  local rc=0; "$@" >/dev/null 2>&1 || rc=$?
  if [[ $rc -eq $want ]]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc, want $want)"; fails=$((fails+1)); fi
}

# --- NAT source scan
mkdir -p "$work/clean" "$work/dirty"
echo 'resource "aws_vpc_endpoint" "s3" {}' > "$work/clean/a.tf"
echo '# aws_nat_gateway is forbidden' >> "$work/clean/a.tf"
printf 'resource "aws_nat_gateway" "x" {\n}\n' > "$work/dirty/a.tf"
expect "nat source: clean passes"     0 "$nat" source "$work/clean"
expect "nat source: nat fails"        1 "$nat" source "$work/dirty"
expect "nat source: repo infra clean" 0 "$nat" source "$repo/infra"
expect "nat: bad usage"               2 "$nat" bogus

# --- NAT plan scan
echo '{"resource_changes":[{"address":"aws_nat_gateway.a","type":"aws_nat_gateway","change":{"actions":["create"]}}]}' > "$work/bad.json"
echo '{"resource_changes":[{"address":"aws_nat_gateway.a","type":"aws_nat_gateway","change":{"actions":["delete"]}}]}' > "$work/del.json"
echo '{"resource_changes":[{"address":"aws_vpc.a","type":"aws_vpc","change":{"actions":["create"]}}]}' > "$work/ok.json"
echo '{}' > "$work/empty.json"
expect "nat plan: create fails"  1 "$nat" plan "$work/bad.json"
expect "nat plan: delete passes" 0 "$nat" plan "$work/del.json"
expect "nat plan: other passes"  0 "$nat" plan "$work/ok.json"
expect "nat plan: empty passes"  0 "$nat" plan "$work/empty.json"

# --- PHI guard
mkdir -p "$work/seed_ok" "$work/seed_ssn" "$work/seed_mrn" "$work/seed_dob"
echo "Title: Onboarding checklist, ticket 2024-11-05, phone 555-0100" > "$work/seed_ok/a.md"
echo "ssn 123-45-6789" > "$work/seed_ssn/a.md"
echo "Patient MRN: 00123456" > "$work/seed_mrn/a.md"
echo "DOB: 04/12/1980" > "$work/seed_dob/a.md"
expect "phi: missing dir passes" 0 "$phi" "$work/nope"
expect "phi: clean passes"       0 "$phi" "$work/seed_ok"
expect "phi: SSN fails"          1 "$phi" "$work/seed_ssn"
expect "phi: MRN fails"          1 "$phi" "$work/seed_mrn"
expect "phi: DOB fails"          1 "$phi" "$work/seed_dob"

[[ $fails -eq 0 ]] && echo "ci_guards_test: all passed" || { echo "ci_guards_test: $fails failed"; exit 1; }
