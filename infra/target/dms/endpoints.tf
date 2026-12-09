# Endpoints. Both read their login from Secrets Manager, so no password enters Terraform
# state or the plan. DMS wants host, port, username and password in the secret (it can't use
# the RDS-managed master secret, which has no host or port), so:
#   source: legacy's `dms` secret (#3: LOGIN REPLICATION + pg_read_all_data; the legacy
#           layer writes host and port into it too)
#   target: a `dms` login on RDS that `make migrate-start` creates (wikijs-migrate task,
#           MODE=prepare) with the password generated here.

locals {
  dms_user = "dms"
}

# --- Secrets Manager access ----------------------------------------------------

data "aws_iam_policy_document" "secrets_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dms.${var.region}.amazonaws.com"] # DMS requires its regional principal here
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# Both secrets use the AWS managed aws/secretsmanager key, so no KMS statement is needed.
data "aws_iam_policy_document" "secrets" {
  statement {
    sid       = "ReadEndpointLogins"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.legacy.dms_secret_arn, aws_secretsmanager_secret.target.arn]
  }
}

resource "aws_iam_role" "secrets" {
  name               = "${local.name}-dms-secrets"
  assume_role_policy = data.aws_iam_policy_document.secrets_assume.json
}

resource "aws_iam_role_policy" "secrets" {
  name   = "dms-endpoint-secrets"
  role   = aws_iam_role.secrets.id
  policy = data.aws_iam_policy_document.secrets.json
}

# --- Target login --------------------------------------------------------------

resource "aws_secretsmanager_secret" "target" {
  name        = "${local.name}/dms/target"
  description = "DMS target login on RDS ({username, password, host, port}); written by Terraform as a write-only value."

  # The layer is destroyed and rebuilt every session; a recovery window would make the
  # name collide on the next `make target-up`.
  recovery_window_in_days = 0

  #checkov:skip=CKV_AWS_149:AWS managed aws/secretsmanager key (ADR-001 footnote 1).
  #checkov:skip=CKV2_AWS_57:Rotation is out of scope: the secret lives for one session.
}

# Ephemeral: generated during plan/apply and never stored in state or the plan file.
ephemeral "random_password" "target" {
  length  = 32
  special = false # alphanumeric: safe in connection strings and SQL literals
}

resource "aws_secretsmanager_secret_version" "target" {
  secret_id = aws_secretsmanager_secret.target.id
  secret_string_wo = jsonencode({
    username = local.dms_user
    password = ephemeral.random_password.target.result
    host     = local.db.db_address
    port     = local.db.db_port
  })
  secret_string_wo_version = 1
}

# --- Endpoints -----------------------------------------------------------------

# DMS verifies RDS's certificate (verify-full: chain and hostname) against the same pinned
# root the Wiki.js tasks use.
resource "aws_dms_certificate" "rds_ca" {
  certificate_id  = "${local.name}-rds-ca"
  certificate_pem = local.rds_ca_pem
}

locals {
  # DMS's documented defaults, stated: the provider sends 0 for a numeric endpoint setting left
  # unset, and DMS takes the 0 (statement timeout off; a 0 KB CSV file cap, see the target).
  execute_timeout_s    = 60
  csv_max_file_size_kb = 32768
}

resource "aws_dms_endpoint" "source" {
  endpoint_id   = "${local.name}-legacy"
  endpoint_type = "source"
  engine_name   = "postgres"
  database_name = local.legacy.db_name

  # Encrypted, not verified: legacy's server certificate is self-signed on the host (#3).
  ssl_mode = "require"

  secrets_manager_arn             = local.legacy.dms_secret_arn
  secrets_manager_access_role_arn = aws_iam_role.secrets.arn

  postgres_settings {
    # DDL capture installs an event trigger, which needs a superuser; legacy's dms role isn't
    # one. Wiki.js only changes its schema on upgrades, and both sides run the pinned release.
    capture_ddls = false
    plugin_name  = "test-decoding" # the built-in test_decoding; legacy runs plain postgres:16 (no pglogical)
    # A LOB above lob_max_size_kb fails the task instead of arriving truncated.
    fail_tasks_on_lob_truncation = true
    map_boolean_as_boolean       = true # needs the same setting on the target endpoint
    execute_timeout              = local.execute_timeout_s
  }

  depends_on = [aws_iam_role_policy.secrets]

  #checkov:skip=CKV_AWS_296:AWS managed aws/dms key (ADR-001 footnote 1).
}

resource "aws_dms_endpoint" "target" {
  endpoint_id   = "${local.name}-rds"
  endpoint_type = "target"
  engine_name   = "postgres"
  database_name = local.db.db_name

  ssl_mode        = "verify-full"
  certificate_arn = aws_dms_certificate.rds_ca.certificate_arn

  secrets_manager_arn             = aws_secretsmanager_secret.target.arn
  secrets_manager_access_role_arn = aws_iam_role.secrets.arn

  postgres_settings {
    # Foreign keys and user triggers off for DMS's own sessions: the full load runs tables in
    # parallel, in no particular order (DMS docs, PostgreSQL target). The source enforced them.
    after_connect_script   = "SET session_replication_role = replica"
    map_boolean_as_boolean = true
    execute_timeout        = local.execute_timeout_s
    # The full load writes each table to CSV files of at most this many KB and COPYs them in.
    # Unset, it reached DMS as 0 and the load spun on the first row of every non-empty table.
    max_file_size = local.csv_max_file_size_kb
  }

  depends_on = [aws_iam_role_policy.secrets, aws_secretsmanager_secret_version.target]

  #checkov:skip=CKV_AWS_296:AWS managed aws/dms key (ADR-001 footnote 1).
}
