# The wikijs-migrate one-off task (migrate-task.js): RDS is private and there's no NAT, so the
# migration's SQL runs inside the VPC, like db-bootstrap (#7): a Fargate task on the mirrored
# Wiki.js image, in the private-app subnets with the app SG. ECS injects the RDS master
# secret and the DMS target secret; the SQL comes from scripts/ (the same files the tests run).

locals {
  migrate_name = "${local.name}-migrate"
  scripts_dir  = "${path.module}/../../../scripts"
}

resource "aws_cloudwatch_log_group" "migrate" {
  name              = "/ecs/${local.migrate_name}"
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

# Execution role only (ECS uses it to start the task); the script makes no AWS calls.
data "aws_iam_policy_document" "migrate_execution" {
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
    resources = ["${aws_cloudwatch_log_group.migrate.arn}:*"]
  }

  statement {
    sid       = "InjectSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.db.master_secret_arn, aws_secretsmanager_secret.target.arn]
  }
}

resource "aws_iam_role" "migrate_execution" {
  name               = "${local.migrate_name}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy" "migrate_execution" {
  name   = "migrate-execution"
  role   = aws_iam_role.migrate_execution.id
  policy = data.aws_iam_policy_document.migrate_execution.json
}

resource "aws_ecs_task_definition" "migrate" {
  family                   = local.migrate_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.migrate_execution.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64" # the mirrored image is the linux/arm64 one
  }

  container_definitions = jsonencode([{
    name      = "migrate"
    image     = local.db.wikijs_image
    essential = true
    # Run from /wiki so require('pg') resolves to the image's own driver (#7 spike).
    workingDirectory = "/wiki"
    entryPoint       = ["node"]
    command          = ["-e", file("${path.module}/migrate-task.js")]

    environment = [
      { name = "DB_HOST", value = local.db.db_address },
      { name = "DB_PORT", value = tostring(local.db.db_port) },
      { name = "DB_NAME", value = local.db.db_name },
      { name = "DB_SSL_CA_PEM", value = local.rds_ca_pem },
      { name = "DMS_USER", value = local.dms_user },
      { name = "PREPARE_SQL", value = file("${local.scripts_dir}/migrate-prepare.sql") },
      { name = "FINALIZE_SQL", value = file("${local.scripts_dir}/migrate-finalize.sql") },
      { name = "SYNC_SEQUENCES_SQL", value = file("${local.scripts_dir}/sync-sequences.sql") },
      { name = "COUNTS_SQL", value = file("${local.scripts_dir}/table-counts.sql") },
    ]
    secrets = [
      { name = "MASTER_USER", valueFrom = "${local.db.master_secret_arn}:username::" },
      { name = "MASTER_PASS", valueFrom = "${local.db.master_secret_arn}:password::" },
      { name = "DMS_PASS", valueFrom = "${aws_secretsmanager_secret.target.arn}:password::" },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.migrate.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "migrate"
      }
    }
  }])

  depends_on = [aws_secretsmanager_secret_version.target]
}
