# Wiki.js service. Settings come from the #7 spike (docs/notes/wikijs-spike.md):
# HA_ACTIVE=true (required with more than one task), DB_SSL_CA = the RDS CA root body
# (verified TLS), ARM64 (the mirrored image), 0.5 vCPU / 1 GiB.

resource "aws_cloudwatch_log_group" "wikijs" {
  name              = "/ecs/${local.name}"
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

# Execution role: pull the image, ship logs, inject the app secret. Nothing else.
data "aws_iam_policy_document" "execution" {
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
    resources = ["${aws_cloudwatch_log_group.wikijs.arn}:*"]
  }

  statement {
    sid       = "InjectAppSecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.db.app_secret_arn]
  }
}

resource "aws_iam_role" "execution" {
  name               = "${local.name}-task-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy" "execution" {
  name   = "wikijs-execution"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution.json
}

# Task role only for ECS Exec (Wiki.js itself makes no AWS calls).
data "aws_iam_policy_document" "exec" {
  statement {
    sid = "EcsExec"
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"] # these actions have no resource-level permissions
  }
}

resource "aws_iam_role" "task" {
  count              = var.enable_ecs_exec ? 1 : 0
  name               = "${local.name}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy" "task_exec" {
  count  = var.enable_ecs_exec ? 1 : 0
  name   = "ecs-exec"
  role   = aws_iam_role.task[0].id
  policy = data.aws_iam_policy_document.exec.json
}

resource "aws_ecs_task_definition" "wikijs" {
  family                   = local.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_cpu)
  memory                   = tostring(var.task_memory)
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = var.enable_ecs_exec ? aws_iam_role.task[0].arn : null

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = local.container_name
    image     = local.db.wikijs_image
    essential = true
    portMappings = [{
      containerPort = local.container_port
      protocol      = "tcp"
    }]
    stopTimeout = 30

    environment = [
      { name = "DB_TYPE", value = "postgres" },
      { name = "DB_HOST", value = local.db.db_address },
      { name = "DB_PORT", value = tostring(local.db.db_port) },
      { name = "DB_NAME", value = local.db.db_name },
      { name = "DB_SSL_CA", value = local.db.db_ca_cert },
      { name = "HA_ACTIVE", value = "true" },
    ]
    secrets = [
      { name = "DB_USER", valueFrom = "${local.db.app_secret_arn}:username::" },
      { name = "DB_PASS", valueFrom = "${local.db.app_secret_arn}:password::" },
    ]

    linuxParameters = var.enable_ecs_exec ? { initProcessEnabled = true } : null

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.wikijs.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "wikijs"
      }
    }
  }])

  #checkov:skip=CKV_AWS_336:Wiki.js writes its page render cache and uploads temp files under /wiki/data.
}

resource "aws_ecs_service" "wikijs" {
  name             = local.name
  cluster          = local.db.ecs_cluster_name
  task_definition  = aws_ecs_task_definition.wikijs.arn
  desired_count    = var.min_tasks
  launch_type      = "FARGATE"
  platform_version = "LATEST"

  enable_execute_command            = var.enable_ecs_exec
  health_check_grace_period_seconds = 60
  availability_zone_rebalancing     = "ENABLED" # spread tasks over both AZs
  propagate_tags                    = "SERVICE"
  enable_ecs_managed_tags           = true

  # Apply fails if the tasks never get healthy, instead of leaving a crash loop behind.
  wait_for_steady_state = true

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = local.network.app_subnet_ids
    security_groups  = [local.network.security_group_ids.app]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.wikijs.arn
    container_name   = local.container_name
    container_port   = local.container_port
  }

  # Autoscaling owns the running count after the first apply.
  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [aws_lb_listener_rule.from_cloudfront, aws_iam_role_policy.execution]
}

resource "aws_appautoscaling_target" "wikijs" {
  service_namespace  = "ecs"
  resource_id        = "service/${local.db.ecs_cluster_name}/${aws_ecs_service.wikijs.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.min_tasks
  max_capacity       = var.max_tasks
}

resource "aws_appautoscaling_policy" "cpu" {
  name               = "${local.name}-cpu-${var.cpu_target}"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.wikijs.service_namespace
  resource_id        = aws_appautoscaling_target.wikijs.resource_id
  scalable_dimension = aws_appautoscaling_target.wikijs.scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = var.cpu_target
    scale_out_cooldown = 60
    scale_in_cooldown  = 300

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}
