# Offline unit tests: mock providers, no AWS calls. Run with `make test`.

variables {
  wikijs_digest = "sha256:024eb003b62eb57001bac7d69abb3ee4ee2e7006141f620115a7a933c6acacca"
}

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      snapshot_identifier = "" # computed; AWS leaves it empty when the DB isn't restored
      address             = "wikijs.abc123.us-west-2.rds.amazonaws.com"
      port                = 5432
      resource_id         = "db-TESTRESOURCEID"
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:us-west-2:111122223333:secret:rds!db-test"
        kms_key_id    = "alias/aws/secretsmanager"
        secret_status = "active"
      }]
    }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/wikijs-test" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs/db/app-test" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:111122223333:log-group:/ecs/test" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-west-2:111122223333:task-definition/wikijs-db-bootstrap:1" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      data_subnet_ids = ["subnet-data-a", "subnet-data-b"]
      app_subnet_ids  = ["subnet-app-a", "subnet-app-b"]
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
  target = data.terraform_remote_state.foundation
  values = {
    outputs = {
      ecr_repository_url = "111122223333.dkr.ecr.us-west-2.amazonaws.com/wikijs"
    }
  }
}

run "rds_dev_defaults" {
  command = apply

  assert {
    condition = (
      aws_db_instance.main.engine == "postgres" &&
      aws_db_instance.main.engine_version == "16" &&
      aws_db_instance.main.instance_class == "db.t4g.micro"
    )
    error_message = "RDS must be PostgreSQL 16 on db.t4g.micro (ADR-001)."
  }

  assert {
    condition     = !aws_db_instance.main.publicly_accessible && !aws_db_instance.main.multi_az && aws_db_instance.main.storage_encrypted
    error_message = "RDS must be private, single-AZ and encrypted."
  }

  assert {
    condition     = aws_db_instance.main.manage_master_user_password
    error_message = "The master password must be RDS-managed."
  }

  assert {
    condition     = toset(aws_db_subnet_group.main.subnet_ids) == toset(["subnet-data-a", "subnet-data-b"])
    error_message = "RDS must live in the private-data subnets."
  }

  assert {
    condition     = toset(aws_db_instance.main.vpc_security_group_ids) == toset(["sg-rds"])
    error_message = "RDS must use only the wikijs-rds security group."
  }

  assert {
    condition     = aws_db_instance.main.skip_final_snapshot && aws_db_instance.main.final_snapshot_identifier == null
    error_message = "Default must skip the final snapshot (ADR-001: no overnight snapshots)."
  }

  assert {
    condition     = aws_db_instance.main.delete_automated_backups
    error_message = "RDS automated backups must be deleted with the instance."
  }
}

run "app_secret" {
  command = apply

  assert {
    condition     = aws_secretsmanager_secret.app.recovery_window_in_days == 0
    error_message = "The app secret needs recovery_window_in_days = 0, or the name collides on rebuild."
  }
}

run "app_password_write_only" {
  command = apply

  assert {
    condition     = aws_secretsmanager_secret_version.app.secret_string_wo == null && aws_secretsmanager_secret_version.app.secret_string_wo_version == 1
    error_message = "The app password must be a write-only value (never in state), versioned by app_password_version."
  }
}

run "bootstrap_task" {
  command = apply

  assert {
    condition = (
      aws_ecs_task_definition.bootstrap.requires_compatibilities == toset(["FARGATE"]) &&
      aws_ecs_task_definition.bootstrap.network_mode == "awsvpc" &&
      aws_ecs_task_definition.bootstrap.runtime_platform[0].cpu_architecture == "ARM64" &&
      aws_ecs_task_definition.bootstrap.task_role_arn == null
    )
    error_message = "db-bootstrap must be an ARM64 Fargate task with no task role (the script makes no AWS calls)."
  }

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.bootstrap.container_definitions)[0].image ==
      "111122223333.dkr.ecr.us-west-2.amazonaws.com/wikijs@sha256:024eb003b62eb57001bac7d69abb3ee4ee2e7006141f620115a7a933c6acacca"
    )
    error_message = "db-bootstrap must run the mirrored image pinned by digest."
  }

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.bootstrap.container_definitions)[0].entryPoint == ["node"] &&
      jsondecode(aws_ecs_task_definition.bootstrap.container_definitions)[0].command == ["-e", file("db-bootstrap.js")] &&
      jsondecode(aws_ecs_task_definition.bootstrap.container_definitions)[0].workingDirectory == "/wiki"
    )
    error_message = "db-bootstrap must run db-bootstrap.js with `node -e` from /wiki (the image's pg driver)."
  }

  assert {
    condition = (
      { for s in jsondecode(aws_ecs_task_definition.bootstrap.container_definitions)[0].secrets : s.name => s.valueFrom } == {
        MASTER_USER = "arn:aws:secretsmanager:us-west-2:111122223333:secret:rds!db-test:username::"
        MASTER_PASS = "arn:aws:secretsmanager:us-west-2:111122223333:secret:rds!db-test:password::"
        DB_USER     = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs/db/app-test:username::"
        DB_PASS     = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs/db/app-test:password::"
      }
    )
    error_message = "ECS must inject the master and app credentials from their secrets (no secret values in the task definition)."
  }

  assert {
    condition = (
      { for e in jsondecode(aws_ecs_task_definition.bootstrap.container_definitions)[0].environment : e.name => e.value }["DB_SSL_CA"] == output.db_ca_cert &&
      startswith(output.db_ca_cert, "MII") && !strcontains(output.db_ca_cert, "-") && !strcontains(output.db_ca_cert, "\n")
    )
    error_message = "DB_SSL_CA must be the bare base64 body of the RDS CA root."
  }

  assert {
    condition     = aws_db_instance.main.ca_cert_identifier == "rds-ca-rsa2048-g1"
    error_message = "The instance's CA must be pinned to the one whose root the tasks verify against."
  }

  assert {
    condition = (
      output.db_bootstrap.subnets == ["subnet-app-a", "subnet-app-b"] &&
      output.db_bootstrap.security_groups == ["sg-app"] &&
      output.db_bootstrap.cluster == "wikijs"
    )
    error_message = "db-bootstrap must run in the app subnets with the app SG (it proves the app path to RDS)."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.bootstrap_execution.statement :
      s.sid == "EcrAuth" ? s.actions == toset(["ecr:GetAuthorizationToken"]) : !contains(s.resources, "*")
    ])
    error_message = "Only ecr:GetAuthorizationToken (no resource-level permissions) may use Resource \"*\"."
  }
}

run "snapshot_opt_in" {
  command = apply

  variables {
    final_snapshot  = true
    snapshot_suffix = "202612061200"
  }

  assert {
    condition     = !aws_db_instance.main.skip_final_snapshot && aws_db_instance.main.final_snapshot_identifier == "wikijs-final-202612061200"
    error_message = "SNAPSHOT=1 must take a timestamped final snapshot."
  }
}

# Restore drill (ADR-001 Amendment 2, #22). These three runs share state, in order.
run "no_restore_by_default" {
  command = apply

  assert {
    condition     = aws_db_instance.main.snapshot_identifier == ""
    error_message = "Without -var restore_snapshot_identifier the DB must not restore from a snapshot."
  }

  assert {
    condition     = !contains(keys(aws_db_instance.main.tags), "backup-plan")
    error_message = "The daily AWS Backup plan was removed (Amendment 2); the DB must not carry its tag."
  }
}

run "restore_from_snapshot" {
  command = apply

  variables {
    restore_snapshot_identifier = "arn:aws:rds:us-west-2:111122223333:snapshot:awsbackup:job-test"
  }

  assert {
    condition     = aws_db_instance.main.snapshot_identifier == "arn:aws:rds:us-west-2:111122223333:snapshot:awsbackup:job-test"
    error_message = "restore_snapshot_identifier must feed snapshot_identifier."
  }
}

run "restore_not_repeated" {
  # A plain apply after a drill (no -var) must leave the restored DB alone: the attribute
  # is optional+computed, so a null config keeps the state value (no forced replacement).
  command = plan

  assert {
    condition     = aws_db_instance.main.snapshot_identifier == "arn:aws:rds:us-west-2:111122223333:snapshot:awsbackup:job-test"
    error_message = "A plan without -var after a restore must not change snapshot_identifier (it would replace the DB)."
  }
}
