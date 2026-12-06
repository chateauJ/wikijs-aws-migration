# Offline unit tests: mock providers, no AWS calls. Run with `make test`.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_backup_vault" {
    defaults = { name = "wikijs" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      address     = "wikijs.abc123.us-west-2.rds.amazonaws.com"
      port        = 5432
      resource_id = "db-TESTRESOURCEID"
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
  mock_resource "aws_lambda_invocation" {
    defaults = { result = "{\"role\":\"wikijs\",\"app_login_tls\":true}" }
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

run "aws_backup" {
  command = apply

  assert {
    condition     = one(aws_backup_plan.rds.rule).target_vault_name == "wikijs"
    error_message = "Recovery points must go to the foundation vault."
  }

  assert {
    condition     = one(one(aws_backup_plan.rds.rule).lifecycle).delete_after == 7
    error_message = "Recovery points must be kept 7 days."
  }

  assert {
    condition     = can(regex("^cron\\(\\d+ \\d+ \\* \\* \\? \\*\\)$", one(aws_backup_plan.rds.rule).schedule))
    error_message = "The backup schedule must be daily."
  }

  assert {
    condition = (
      one(aws_backup_selection.rds.selection_tag).key == "backup-plan" &&
      aws_db_instance.main.tags["backup-plan"] == one(aws_backup_selection.rds.selection_tag).value
    )
    error_message = "The selection must pick the DB by its backup-plan tag."
  }
}

run "bootstrap_lambda" {
  command = apply

  assert {
    condition = (
      toset(one(aws_lambda_function.db_bootstrap.vpc_config).subnet_ids) == toset(["subnet-app-a", "subnet-app-b"]) &&
      toset(one(aws_lambda_function.db_bootstrap.vpc_config).security_group_ids) == toset(["sg-app"])
    )
    error_message = "db-bootstrap must run in the app subnets with the app SG (it proves the app path to RDS)."
  }

  assert {
    condition = (
      aws_lambda_function.db_bootstrap.environment[0].variables["MASTER_SECRET_ARN"] == aws_db_instance.main.master_user_secret[0].secret_arn &&
      aws_lambda_function.db_bootstrap.environment[0].variables["APP_SECRET_ARN"] == aws_secretsmanager_secret.app.arn &&
      aws_lambda_function.db_bootstrap.environment[0].variables["APP_USERNAME"] == "wikijs"
    )
    error_message = "db-bootstrap must get the master and app secret ARNs and the app username."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.bootstrap.statement :
      s.sid == "GeneratePassword" ? s.actions == toset(["secretsmanager:GetRandomPassword"]) : !contains(s.resources, "*")
    ])
    error_message = "Only GetRandomPassword (no resource-level permissions) may use Resource \"*\"."
  }

  assert {
    condition = (
      aws_lambda_invocation.db_bootstrap.triggers["db_resource_id"] == "db-TESTRESOURCEID" &&
      output.db_bootstrap_result.role == "wikijs"
    )
    error_message = "The bootstrap must re-run when the DB is replaced, and its result must be exposed."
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
