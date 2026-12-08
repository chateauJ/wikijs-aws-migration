# App DB user (Issues #6, #7). The DB is private and there's no NAT, so Terraform can't reach
# it from a laptop. Instead `make db-bootstrap` (run by `make target-up` after this layer)
# starts a one-off Fargate task on the mirrored Wiki.js image, in the private-app subnets
# with the *app* security group, so each run doubles as the "app SG can connect" check:
#   1. Terraform writes a generated password to the app secret as a write-only value, so it
#      never enters state; ECS injects it (and the RDS-managed master secret) at task start,
#   2. db-bootstrap.js connects over verified TLS as the master user and creates or updates
#      the app role, making it the owner of the wiki database,
#   3. it logs in as the app user (and sets Wiki.js offline mode once the schema exists).
# It replaces the #6 Lambda: task ENIs are released when the task stops, while the Lambda's
# Hyperplane ENIs held up the network destroy for ~18 minutes.

locals {
  bootstrap_name = "${local.name}-db-bootstrap"
  ecr_repo_arn   = "arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${local.name}"
  wikijs_image   = "${local.foundation.ecr_repository_url}@${var.wikijs_digest}"
}

resource "aws_secretsmanager_secret" "app" {
  name        = "${local.name}/db/app"
  description = "Wiki.js DB login ({username, password}); written by Terraform as a write-only value."

  # The layer is destroyed and rebuilt every session; a recovery window would make the
  # name collide on the next `make target-up`.
  recovery_window_in_days = 0

  #checkov:skip=CKV_AWS_149:AWS managed aws/secretsmanager key (ADR-001 footnote 1).
  #checkov:skip=CKV2_AWS_57:Rotation is out of scope: the secret lives for one session.
}

# Ephemeral: generated during plan/apply and never stored in state or the plan file.
ephemeral "random_password" "app" {
  length  = 32
  special = false # alphanumeric: safe in connection URLs and SQL literals
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id                = aws_secretsmanager_secret.app.id
  secret_string_wo         = jsonencode({ username = var.app_username, password = ephemeral.random_password.app.result })
  secret_string_wo_version = var.app_password_version
}

# Free, and the compute layer's service runs in it too (it must exist before the bootstrap).
resource "aws_ecs_cluster" "main" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "disabled"
  }

  #checkov:skip=CKV_AWS_65:Container Insights costs extra; ALB/RDS alarms and task logs cover dev (#7).
}

resource "aws_cloudwatch_log_group" "bootstrap" {
  name              = "/ecs/${local.bootstrap_name}"
  retention_in_days = 7

  #checkov:skip=CKV_AWS_158:AWS managed encryption (ADR-001 footnote 1).
  #checkov:skip=CKV_AWS_338:Dev logs; 7 days is enough and the layer is destroyed per session.
}

data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# Execution role only (ECS uses it to start the task). The script itself makes no AWS calls,
# so the task has no task role.
data "aws_iam_policy_document" "bootstrap_execution" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"] # has no resource-level permissions
    resources = ["*"]
  }

  statement {
    sid       = "PullWikijsImage"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [local.ecr_repo_arn]
  }

  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.bootstrap.arn}:*"]
  }

  statement {
    sid       = "InjectSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_db_instance.main.master_user_secret[0].secret_arn, aws_secretsmanager_secret.app.arn]
  }
}

resource "aws_iam_role" "bootstrap_execution" {
  name               = "${local.bootstrap_name}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy" "bootstrap_execution" {
  name   = "db-bootstrap-execution"
  role   = aws_iam_role.bootstrap_execution.id
  policy = data.aws_iam_policy_document.bootstrap_execution.json
}

resource "aws_ecs_task_definition" "bootstrap" {
  family                   = local.bootstrap_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.bootstrap_execution.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64" # the mirrored image is the linux/arm64 one
  }

  container_definitions = jsonencode([{
    name      = "db-bootstrap"
    image     = local.wikijs_image
    essential = true
    # Run from /wiki so require('pg') resolves to the image's own driver (spike, #7).
    workingDirectory = "/wiki"
    entryPoint       = ["node"]
    command          = ["-e", file("${path.module}/db-bootstrap.js")]

    environment = [
      { name = "DB_HOST", value = aws_db_instance.main.address },
      { name = "DB_PORT", value = tostring(aws_db_instance.main.port) },
      { name = "DB_NAME", value = var.db_name },
      { name = "DB_SSL_CA", value = local.rds_ca_body },
    ]
    secrets = [
      { name = "MASTER_USER", valueFrom = "${aws_db_instance.main.master_user_secret[0].secret_arn}:username::" },
      { name = "MASTER_PASS", valueFrom = "${aws_db_instance.main.master_user_secret[0].secret_arn}:password::" },
      { name = "DB_USER", valueFrom = "${aws_secretsmanager_secret.app.arn}:username::" },
      { name = "DB_PASS", valueFrom = "${aws_secretsmanager_secret.app.arn}:password::" },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.bootstrap.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "db-bootstrap"
      }
    }
  }])

  depends_on = [aws_secretsmanager_secret_version.app]
}
