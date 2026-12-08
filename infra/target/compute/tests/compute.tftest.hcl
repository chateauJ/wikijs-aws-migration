# Offline unit tests: mock providers, no AWS calls. Run with `make test`.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_lb" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:us-west-2:111122223333:loadbalancer/app/wikijs/abc"
      arn_suffix = "app/wikijs/abc"
      dns_name   = "wikijs-123.us-west-2.elb.amazonaws.com"
      zone_id    = "Z1H1FL5HABSF5"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:us-west-2:111122223333:targetgroup/wikijs/def"
      arn_suffix = "targetgroup/wikijs/def"
    }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:111122223333:listener/app/wikijs/abc/ghi" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/wikijs-test" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:111122223333:log-group:/ecs/wikijs" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-west-2:111122223333:task-definition/wikijs:1" }
  }
}

override_data {
  target = data.terraform_remote_state.foundation
  values = {
    outputs = {
      origin_certificate_arn = "arn:aws:acm:us-west-2:111122223333:certificate/origin"
      hosted_zone_id         = "ZHOSTED"
      alerts_topic_arn       = "arn:aws:sns:us-west-2:111122223333:wikijs-alerts"
    }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      vpc_id            = "vpc-target"
      public_subnet_ids = ["subnet-public-a", "subnet-public-b"]
      app_subnet_ids    = ["subnet-app-a", "subnet-app-b"]
      security_group_ids = {
        alb       = "sg-alb"
        app       = "sg-app"
        rds       = "sg-rds"
        dms       = "sg-dms"
        endpoints = "sg-endpoints"
      }
    }
  }
}

override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      db_address       = "wikijs.abc123.us-west-2.rds.amazonaws.com"
      db_port          = 5432
      db_name          = "wiki"
      db_instance_id   = "wikijs"
      app_secret_arn   = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs/db/app-test"
      db_ca_cert       = "MIIEtestCAbody"
      ecs_cluster_name = "wikijs"
      wikijs_image     = "111122223333.dkr.ecr.us-west-2.amazonaws.com/wikijs@sha256:024eb003b62eb57001bac7d69abb3ee4ee2e7006141f620115a7a933c6acacca"
    }
  }
}

run "alb_only_from_cloudfront" {
  command = apply

  assert {
    condition = (
      !aws_lb.main.internal &&
      toset(aws_lb.main.subnets) == toset(["subnet-public-a", "subnet-public-b"]) &&
      toset(aws_lb.main.security_groups) == toset(["sg-alb"]) &&
      aws_lb.main.drop_invalid_header_fields
    )
    error_message = "The ALB must sit in the public subnets with only the wikijs-alb SG (CloudFront prefix list)."
  }

  assert {
    condition = (
      aws_lb_listener.https.port == 443 && aws_lb_listener.https.protocol == "HTTPS" &&
      aws_lb_listener.https.certificate_arn == "arn:aws:acm:us-west-2:111122223333:certificate/origin" &&
      startswith(aws_lb_listener.https.ssl_policy, "ELBSecurityPolicy-TLS13")
    )
    error_message = "The listener must be HTTPS on 443 with the regional origin cert and a TLS 1.3 policy."
  }

  assert {
    condition = (
      aws_lb_listener.https.default_action[0].type == "fixed-response" &&
      aws_lb_listener.https.default_action[0].fixed_response[0].status_code == "403"
    )
    error_message = "Requests without the origin header must get a 403."
  }

  assert {
    condition = (
      one(aws_lb_listener_rule.from_cloudfront.condition).http_header[0].http_header_name == "X-Origin-Verify" &&
      one(aws_lb_listener_rule.from_cloudfront.condition).http_header[0].values == toset([random_password.origin_header.result]) &&
      length(random_password.origin_header.result) >= 32 &&
      aws_lb_listener_rule.from_cloudfront.action[0].type == "forward"
    )
    error_message = "Only requests with the secret origin header may be forwarded to Wiki.js."
  }

  assert {
    condition     = aws_route53_record.origin.name == "origin-wiki.chaujason.dev" && aws_route53_record.origin.zone_id == "ZHOSTED"
    error_message = "The ALB must be published as origin-wiki.<domain> in the imported zone."
  }
}

run "target_group_health" {
  command = apply

  assert {
    condition = (
      aws_lb_target_group.wikijs.target_type == "ip" && aws_lb_target_group.wikijs.port == 3000 &&
      aws_lb_target_group.wikijs.health_check[0].path == "/healthz" &&
      aws_lb_target_group.wikijs.health_check[0].matcher == "200"
    )
    error_message = "Targets are task IPs on 3000, checked on /healthz (verified for the pinned tag)."
  }
}

run "task_definition" {
  command = apply

  assert {
    condition = (
      aws_ecs_task_definition.wikijs.runtime_platform[0].cpu_architecture == "ARM64" &&
      aws_ecs_task_definition.wikijs.cpu == "512" && aws_ecs_task_definition.wikijs.memory == "1024" &&
      aws_ecs_task_definition.wikijs.task_role_arn == null
    )
    error_message = "Wiki.js runs as an ARM64 0.5 vCPU / 1 GiB task, with no task role unless ECS Exec is on."
  }

  assert {
    condition = (
      { for e in jsondecode(aws_ecs_task_definition.wikijs.container_definitions)[0].environment : e.name => e.value } == {
        DB_TYPE   = "postgres"
        DB_HOST   = "wikijs.abc123.us-west-2.rds.amazonaws.com"
        DB_PORT   = "5432"
        DB_NAME   = "wiki"
        DB_SSL_CA = "MIIEtestCAbody"
        HA_ACTIVE = "true"
      }
    )
    error_message = "Wiki.js needs HA_ACTIVE=true and DB_SSL_CA (spike, #7), and no secret values in plain env."
  }

  assert {
    condition = (
      { for s in jsondecode(aws_ecs_task_definition.wikijs.container_definitions)[0].secrets : s.name => s.valueFrom } == {
        DB_USER = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs/db/app-test:username::"
        DB_PASS = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs/db/app-test:password::"
      }
    )
    error_message = "The DB login must come from the app secret."
  }

  assert {
    condition     = endswith(jsondecode(aws_ecs_task_definition.wikijs.container_definitions)[0].image, "/wikijs@sha256:024eb003b62eb57001bac7d69abb3ee4ee2e7006141f620115a7a933c6acacca")
    error_message = "The service must run the mirrored image pinned by digest."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.execution.statement :
      s.sid == "EcrAuth" ? s.actions == toset(["ecr:GetAuthorizationToken"]) : !contains(s.resources, "*")
    ])
    error_message = "Only ecr:GetAuthorizationToken (no resource-level permissions) may use Resource \"*\"."
  }
}

run "service_dev_defaults" {
  command = apply

  assert {
    condition = (
      aws_ecs_service.wikijs.desired_count == 1 &&
      aws_ecs_service.wikijs.cluster == "wikijs" &&
      toset(aws_ecs_service.wikijs.network_configuration[0].subnets) == toset(["subnet-app-a", "subnet-app-b"]) &&
      toset(aws_ecs_service.wikijs.network_configuration[0].security_groups) == toset(["sg-app"]) &&
      !aws_ecs_service.wikijs.network_configuration[0].assign_public_ip
    )
    error_message = "The service must run min_tasks private tasks across both app subnets with the app SG."
  }

  assert {
    condition     = aws_ecs_service.wikijs.deployment_circuit_breaker[0].rollback && aws_ecs_service.wikijs.wait_for_steady_state
    error_message = "A failed deployment must roll back and fail the apply."
  }

  assert {
    condition = (
      aws_appautoscaling_target.wikijs.min_capacity == 1 && aws_appautoscaling_target.wikijs.max_capacity == 3 &&
      aws_appautoscaling_policy.cpu.target_tracking_scaling_policy_configuration[0].target_value == 60 &&
      aws_appautoscaling_policy.cpu.target_tracking_scaling_policy_configuration[0].predefined_metric_specification[0].predefined_metric_type == "ECSServiceAverageCPUUtilization"
    )
    error_message = "Autoscaling: min_tasks to 3, target tracking at 60% CPU (ADR-001)."
  }

  assert {
    condition     = length(aws_iam_role.task) == 0 && !aws_ecs_service.wikijs.enable_execute_command
    error_message = "ECS Exec must be off by default."
  }
}

run "rehearsal_two_tasks" {
  command   = plan
  state_key = "fresh" # a new session: the service is created with MIN_TASKS tasks

  variables {
    min_tasks = 2
  }

  assert {
    condition     = aws_ecs_service.wikijs.desired_count == 2 && aws_appautoscaling_target.wikijs.min_capacity == 2
    error_message = "MIN_TASKS=2 must start and keep at least 2 tasks."
  }
}

run "raise_min_on_running_service" {
  # Mid-session: desired_count is left to autoscaling (ignore_changes), so the raise comes
  # from min_capacity, which App Auto Scaling enforces right away.
  command = plan

  variables {
    min_tasks = 2
  }

  assert {
    condition     = aws_appautoscaling_target.wikijs.min_capacity == 2
    error_message = "Raising MIN_TASKS on a running service must raise the autoscaling minimum."
  }
}

run "min_tasks_bounds" {
  command = plan

  variables {
    min_tasks = 4
  }

  expect_failures = [var.min_tasks]
}

run "ecs_exec_opt_in" {
  command = apply

  variables {
    enable_ecs_exec = true
  }

  assert {
    condition = (
      aws_ecs_service.wikijs.enable_execute_command &&
      aws_ecs_task_definition.wikijs.task_role_arn == aws_iam_role.task[0].arn &&
      jsondecode(aws_ecs_task_definition.wikijs.container_definitions)[0].linuxParameters.initProcessEnabled
    )
    error_message = "ECS_EXEC=1 must add the task role and enable execute-command."
  }
}

run "alarms_to_sns" {
  command = apply

  assert {
    condition = alltrue([
      for a in [aws_cloudwatch_metric_alarm.alb_5xx, aws_cloudwatch_metric_alarm.unhealthy_hosts, aws_cloudwatch_metric_alarm.rds_cpu, aws_cloudwatch_metric_alarm.rds_free_storage] :
      a.alarm_actions == toset(["arn:aws:sns:us-west-2:111122223333:wikijs-alerts"])
    ])
    error_message = "Every alarm must notify the foundation SNS topic."
  }

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.unhealthy_hosts.dimensions["TargetGroup"] == "targetgroup/wikijs/def" &&
      aws_cloudwatch_metric_alarm.rds_cpu.dimensions["DBInstanceIdentifier"] == "wikijs" &&
      aws_cloudwatch_metric_alarm.rds_free_storage.threshold == 2147483648
    )
    error_message = "Alarms must watch this target group and the wikijs DB instance."
  }
}
