# App DB user (Issue #6). The DB is private and there's no NAT, so Terraform can't reach it
# from a laptop. Instead a small Lambda runs in the private-app subnets with the *app*
# security group, which makes each run double as the "app SG can connect" check:
#   1. the app secret gets a generated password the first time (Terraform never sees it),
#   2. it connects over TLS as the RDS master user and creates or updates the app role,
#      making it the owner of the wiki database,
#   3. it logs in as the app user to prove the credentials and the SG path work.
# Terraform invokes it on every apply that changes the DB or the code; a failure fails the apply.

locals {
  bootstrap_name = "${local.name}-db-bootstrap"
  bootstrap_zip  = "${path.module}/lambda/build/db-bootstrap.zip"
}

resource "aws_secretsmanager_secret" "app" {
  name        = "${local.name}/db/app"
  description = "Wiki.js DB login ({username, password}); the password is set by the db-bootstrap Lambda."

  # The layer is destroyed and rebuilt every session; a recovery window would make the
  # name collide on the next `make target-up`.
  recovery_window_in_days = 0

  #checkov:skip=CKV_AWS_149:AWS managed aws/secretsmanager key (ADR-001 footnote 1).
  #checkov:skip=CKV2_AWS_57:Rotation is out of scope: the secret lives for one session.
}

resource "aws_cloudwatch_log_group" "bootstrap" {
  name              = "/aws/lambda/${local.bootstrap_name}"
  retention_in_days = 7

  #checkov:skip=CKV_AWS_158:AWS managed encryption (ADR-001 footnote 1).
  #checkov:skip=CKV_AWS_338:Dev logs; 7 days is enough and the layer is destroyed per session.
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "bootstrap" {
  statement {
    sid       = "ReadMasterSecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_db_instance.main.master_user_secret[0].secret_arn]
  }

  statement {
    sid       = "ManageAppSecret"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue"]
    resources = [aws_secretsmanager_secret.app.arn]
  }

  statement {
    sid       = "GeneratePassword"
    actions   = ["secretsmanager:GetRandomPassword"] # has no resource-level permissions
    resources = ["*"]
  }

  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.bootstrap.arn}:*"]
  }
}

resource "aws_iam_role" "bootstrap" {
  name               = local.bootstrap_name
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy" "bootstrap" {
  name   = "db-bootstrap"
  role   = aws_iam_role.bootstrap.id
  policy = data.aws_iam_policy_document.bootstrap.json
}

# ENI management for a VPC function (AWS managed policy, no log permissions beyond the above).
resource "aws_iam_role_policy_attachment" "bootstrap_vpc" {
  role       = aws_iam_role.bootstrap.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaENIManagementAccess"
}

resource "aws_lambda_function" "db_bootstrap" {
  function_name = local.bootstrap_name
  description   = "Creates/updates the Wiki.js DB role from inside the VPC (Issue #6)"
  role          = aws_iam_role.bootstrap.arn
  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "handler.handler"
  timeout       = 60
  memory_size   = 256

  filename = local.bootstrap_zip
  # Missing zip (fresh clone, `make down`): no hash, nothing to read. `make target-up` builds it first.
  source_code_hash = fileexists(local.bootstrap_zip) ? filebase64sha256(local.bootstrap_zip) : null

  vpc_config {
    subnet_ids         = local.network.app_subnet_ids
    security_group_ids = [local.network.security_group_ids.app]
  }

  environment {
    variables = {
      DB_HOST           = aws_db_instance.main.address
      DB_PORT           = tostring(aws_db_instance.main.port)
      DB_NAME           = var.db_name
      APP_USERNAME      = var.app_username
      MASTER_SECRET_ARN = aws_db_instance.main.master_user_secret[0].secret_arn
      APP_SECRET_ARN    = aws_secretsmanager_secret.app.arn
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.bootstrap,
    aws_iam_role_policy.bootstrap,
    aws_iam_role_policy_attachment.bootstrap_vpc,
  ]

  #checkov:skip=CKV_AWS_116:Invoked synchronously by Terraform only; a failure fails the apply, so no DLQ.
  #checkov:skip=CKV_AWS_173:Environment holds only hostnames and secret ARNs, no secret values.
  #checkov:skip=CKV_AWS_272:Code signing is out of scope for a dev bootstrap function.
  #checkov:skip=CKV_AWS_50:X-Ray tracing is out of scope (and would need another VPC endpoint).
  #checkov:skip=CKV_AWS_115:Reserved concurrency can fail on accounts with a 10-execution limit; it runs once per apply.
}

resource "aws_lambda_invocation" "db_bootstrap" {
  function_name = aws_lambda_function.db_bootstrap.function_name
  input         = jsonencode({ action = "bootstrap" })

  # Re-run when the DB is replaced or the code changes.
  triggers = {
    db_resource_id = aws_db_instance.main.resource_id
    code           = aws_lambda_function.db_bootstrap.source_code_hash
  }
}
