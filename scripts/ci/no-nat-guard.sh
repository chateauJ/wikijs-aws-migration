#!/usr/bin/env bash
# Fails if a NAT Gateway would exist (CLAUDE.md: no NAT Gateway).
#   no-nat-guard.sh source <dir>      scans *.tf for `resource "aws_nat_gateway"`
#   no-nat-guard.sh plan <plan.json>  scans `terraform show -json` output for creates/updates
set -euo pipefail

mode=${1:-}; target=${2:-}
case "$mode" in
  source)
    [[ -d "$target" ]] || { echo "usage: $0 source <dir>" >&2; exit 2; }
    if hits=$(grep -rnE --include='*.tf' '^[[:space:]]*resource[[:space:]]+"aws_nat_gateway"' "$target"); then
      echo "ERROR: NAT Gateway is forbidden:" >&2; echo "$hits" >&2; exit 1
    fi ;;
  plan)
    [[ -f "$target" ]] || { echo "usage: $0 plan <plan.json>" >&2; exit 2; }
    bad=$(jq -r '[.resource_changes[]? | select(.type == "aws_nat_gateway")
                  | select(.change.actions | any(. == "create" or . == "update"))
                  | .address] | join(", ")' "$target")
    if [[ -n "$bad" ]]; then echo "ERROR: plan adds NAT Gateway: $bad" >&2; exit 1; fi ;;
  *) echo "usage: $0 source <dir> | plan <plan.json>" >&2; exit 2 ;;
esac
echo "no-nat-guard ($mode): ok"
