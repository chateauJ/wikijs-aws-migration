#!/usr/bin/env bash
# Run the one-off db-bootstrap Fargate task (Issue #7) and fail unless it exits 0.
# Called by `make db-bootstrap` (and `make target-up` after the data layer). The task's
# cluster, definition and network come from the data layer's `db_bootstrap` output.
# Optional: TF, AWS (binaries, for tests), REGION (us-west-2), DATA (data layer dir).
set -euo pipefail
exec "$(dirname "$0")/run-task.sh" run "${DATA:-infra/target/data}" db_bootstrap
