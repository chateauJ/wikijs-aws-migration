# Offline unit tests: mock providers, no AWS calls. Run with `make test`.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_dms_replication_instance" {
    defaults = { replication_instance_arn = "arn:aws:dms:us-west-2:111122223333:rep:INSTANCE" }
  }
  mock_resource "aws_dms_certificate" {
    defaults = { certificate_arn = "arn:aws:dms:us-west-2:111122223333:cert:RDSCA" }
  }
  mock_resource "aws_dms_endpoint" {
    defaults = { endpoint_arn = "arn:aws:dms:us-west-2:111122223333:endpoint:EP" }
  }
  mock_resource "aws_dms_replication_task" {
    defaults = { replication_task_arn = "arn:aws:dms:us-west-2:111122223333:task:TASK" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs/dms/target-test" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/wikijs-test" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:111122223333:log-group:test" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-west-2:111122223333:task-definition/wikijs-migrate:1" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      data_subnet_ids = ["subnet-data-a", "subnet-data-b"]
      app_subnet_ids  = ["subnet-app-a", "subnet-app-b"]
      security_group_ids = {
        alb = "sg-alb", app = "sg-app", rds = "sg-rds", dms = "sg-dms", endpoints = "sg-endpoints"
      }
    }
  }
}

override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      db_address        = "wikijs.abc123.us-west-2.rds.amazonaws.com"
      db_port           = 5432
      db_name           = "wiki"
      master_secret_arn = "arn:aws:secretsmanager:us-west-2:111122223333:secret:rds!db-test"
      db_ca_cert        = "MIIEBjCCAu6gAwIBAgIJAMc0ZzaSUK51MA0GCSqGSIb3DQEBCwUAMIGPMQswCQYDVQQGEwJVUzEQMA4GA1UEBwwHU2VhdHRsZTETMBEGA1UECAwKV2FzaGluZ3RvbjEiMCAGA1UECgwZ"
      ecs_cluster_name  = "wikijs"
      wikijs_image      = "111122223333.dkr.ecr.us-west-2.amazonaws.com/wikijs@sha256:024eb003b62eb57001bac7d69abb3ee4ee2e7006141f620115a7a933c6acacca"
    }
  }
}

override_data {
  target = data.terraform_remote_state.legacy
  values = {
    outputs = {
      db_name        = "wiki"
      dms_secret_arn = "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/db/dms-test"
    }
  }
}

run "replication_instance_is_small_private_and_in_the_data_subnets" {
  command = apply

  assert {
    condition = (
      aws_dms_replication_instance.main.replication_instance_class == "dms.t3.small" &&
      aws_dms_replication_instance.main.engine_version == "3.6.1" &&
      !aws_dms_replication_instance.main.publicly_accessible &&
      !aws_dms_replication_instance.main.multi_az
    )
    error_message = "The instance must be the smallest orderable class (dms.t3.small), DMS 3.6.1, private, single-AZ."
  }

  assert {
    condition = (
      aws_dms_replication_subnet_group.main.subnet_ids == toset(["subnet-data-a", "subnet-data-b"]) &&
      aws_dms_replication_instance.main.vpc_security_group_ids == toset(["sg-dms"])
    )
    error_message = "DMS runs in the private-data subnets with the network layer's dms SG only."
  }

  assert {
    condition = (
      aws_cloudwatch_log_group.tasks.name == "dms-tasks-${aws_dms_replication_instance.main.replication_instance_id}" &&
      aws_cloudwatch_log_group.tasks.retention_in_days == 7
    )
    error_message = "The task log group must be the one DMS writes to (dms-tasks-<instance id>), so it gets retention and tags."
  }
}

run "endpoints_read_their_logins_from_secrets_manager" {
  command = apply

  assert {
    condition = alltrue([for ep in [aws_dms_endpoint.source, aws_dms_endpoint.target] :
      ep.username == null && ep.password == null && ep.server_name == null &&
      ep.secrets_manager_access_role_arn == aws_iam_role.secrets.arn
    ])
    error_message = "Endpoints must take host, port and login from Secrets Manager only (no password in state)."
  }

  assert {
    condition = (
      aws_dms_endpoint.source.secrets_manager_arn == "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/db/dms-test" &&
      aws_dms_endpoint.target.secrets_manager_arn == aws_secretsmanager_secret.target.arn &&
      aws_dms_endpoint.source.database_name == "wiki" && aws_dms_endpoint.target.database_name == "wiki"
    )
    error_message = "Source = legacy's dms secret, target = this layer's DMS login; both on database wiki."
  }

  assert {
    condition = (
      one(data.aws_iam_policy_document.secrets_assume.statement[0].principals).identifiers == toset(["dms.us-west-2.amazonaws.com"]) &&
      data.aws_iam_policy_document.secrets.statement[0].actions == toset(["secretsmanager:GetSecretValue"]) &&
      data.aws_iam_policy_document.secrets.statement[0].resources == toset([
        "arn:aws:secretsmanager:us-west-2:111122223333:secret:wikijs-legacy/db/dms-test",
        aws_secretsmanager_secret.target.arn,
      ])
    )
    error_message = "DMS's secrets role: its regional principal, GetSecretValue on the two endpoint secrets only."
  }

  assert {
    condition = (
      aws_secretsmanager_secret.target.recovery_window_in_days == 0 &&
      aws_secretsmanager_secret_version.target.secret_string_wo_version == 1
    )
    error_message = "The target login is written once as a write-only value, and its secret can be recreated next session."
  }
}

run "source_is_legacy_over_tls_without_ddl_capture" {
  command = apply

  assert {
    condition = (
      aws_dms_endpoint.source.endpoint_type == "source" &&
      aws_dms_endpoint.source.ssl_mode == "require" &&
      one(aws_dms_endpoint.source.postgres_settings).capture_ddls == false &&
      one(aws_dms_endpoint.source.postgres_settings).plugin_name == "test-decoding"
    )
    error_message = "Legacy source: TLS (self-signed, so require), no DDL capture (dms isn't a superuser), test_decoding."
  }

  assert {
    condition = (
      one(aws_dms_endpoint.source.postgres_settings).fail_tasks_on_lob_truncation == true &&
      one(aws_dms_endpoint.source.postgres_settings).map_boolean_as_boolean == true &&
      one(aws_dms_endpoint.target.postgres_settings).map_boolean_as_boolean == true
    )
    error_message = "A LOB over the cap must fail the task, not arrive truncated; booleans stay booleans (needs both endpoints)."
  }
}

run "target_is_rds_verified_with_fk_checks_off" {
  command = apply

  assert {
    condition = (
      aws_dms_endpoint.target.endpoint_type == "target" &&
      aws_dms_endpoint.target.ssl_mode == "verify-full" &&
      aws_dms_endpoint.target.certificate_arn == aws_dms_certificate.rds_ca.certificate_arn
    )
    error_message = "RDS target: verify-full against the pinned RDS CA."
  }

  assert {
    condition = (
      startswith(aws_dms_certificate.rds_ca.certificate_pem, "-----BEGIN CERTIFICATE-----\nMIIEBjCC") &&
      endswith(aws_dms_certificate.rds_ca.certificate_pem, "\n-----END CERTIFICATE-----\n") &&
      alltrue([for l in split("\n", trimspace(aws_dms_certificate.rds_ca.certificate_pem)) : length(l) <= 64])
    )
    error_message = "The DMS certificate must be the data layer's CA body wrapped as PEM (64-character lines)."
  }

  assert {
    condition     = one(aws_dms_endpoint.target.postgres_settings).after_connect_script == "SET session_replication_role = replica"
    error_message = "DMS's target sessions must skip FK checks: the full load runs tables in parallel, in any order."
  }

  assert {
    condition = (
      one(aws_dms_endpoint.target.postgres_settings).max_file_size == 32768 &&
      one(aws_dms_endpoint.target.postgres_settings).execute_timeout == 60 &&
      one(aws_dms_endpoint.source.postgres_settings).execute_timeout == 60
    )
    error_message = "DMS's defaults must be stated (32 MB CSV files, 60 s statements): unset, the provider sends 0, and a 0 KB CSV cap stalls the full load."
  }
}

run "task_is_a_stopped_full_load_and_cdc_of_the_wiki_tables" {
  command = apply

  assert {
    condition = (
      aws_dms_replication_task.migrate.migration_type == "full-load-and-cdc" &&
      aws_dms_replication_task.migrate.start_replication_task == false
    )
    error_message = "Full load + CDC, created stopped: `make migrate-start` parks Wiki.js and prepares RDS first."
  }

  assert {
    condition = (
      [for r in jsondecode(aws_dms_replication_task.migrate.table_mappings).rules :
        [r["rule-action"], r["object-locator"]["schema-name"], r["object-locator"]["table-name"]]
      if r["rule-type"] == "selection"] ==
      [["include", "public", "%"], ["exclude", "public", "brute"], ["exclude", "public", "sessions"]]
    )
    error_message = "Every table in public except the runtime tables brute and sessions."
  }

  assert {
    condition = (
      [for r in jsondecode(aws_dms_replication_task.migrate.table_mappings).rules :
        "${r["object-locator"]["table-name"]}.${r["object-locator"]["column-name"]}"
      if r["rule-type"] == "validation"] == local.boolean_columns &&
      alltrue([for r in jsondecode(aws_dms_replication_task.migrate.table_mappings).rules :
        r["rule-target"] == "column" && r["rule-action"] == "override-validation-function" &&
        r["object-locator"]["schema-name"] == "public" &&
        r["source-function"] == "CAST(\"${r["object-locator"]["column-name"]}\" AS INTEGER)" &&
        r["target-function"] == r["source-function"]
      if r["rule-type"] == "validation"]) &&
      length(local.boolean_columns) == 23 &&
      length(distinct([for r in jsondecode(aws_dms_replication_task.migrate.table_mappings).rules : r["rule-id"]])) ==
      length(jsondecode(aws_dms_replication_task.migrate.table_mappings).rules)
    )
    error_message = "Each boolean column is validated as CAST(\"column\" AS INTEGER) on both sides (the validator reads source and target booleans differently); rule ids are unique."
  }

  assert {
    condition     = strcontains(file("${path.module}/../../../scripts/table-counts.sql"), "NOT IN ('brute', 'sessions')")
    error_message = "scripts/table-counts.sql must leave out the same tables as the DMS mapping, or verify-data compares different sets."
  }
}

run "task_settings" {
  command = apply

  assert {
    condition = (
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).FullLoadSettings.TargetTablePrepMode == "DO_NOTHING" &&
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).ControlTablesSettings.ControlSchema == "awsdms"
    )
    error_message = "DO_NOTHING (migrate-prepare.sql empties the tables in one TRUNCATE; DMS's per-table one hits the FKs); control tables in awsdms."
  }

  assert {
    condition = (
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).TargetMetadata.LimitedSizeLobMode == true &&
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).TargetMetadata.FullLobMode == false &&
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).TargetMetadata.LobMaxSize == 128 &&
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).FullLoadSettings.CommitRate == 500 &&
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).FullLoadSettings.MaxFullLoadSubTasks == 2
    )
    error_message = "Limited LOB mode at 128 KB, with commit rate and parallelism lowered to bound LOB memory on a dms.t3.small."
  }

  assert {
    condition = (
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).StreamBufferSettings.StreamBufferCount == 3 &&
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).StreamBufferSettings.StreamBufferSizeInMB == 36
    )
    error_message = "Stream buffers sized by AWS's rule for 128 KB LOBs x 4 bytes/char x 4 LOB columns x 3 buffers x 2 subtasks x 3 = 36 MB (8 MB stalled the live load)."
  }

  assert {
    condition = (
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).ValidationSettings.EnableValidation == true &&
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).Logging.EnableLogging == true &&
      alltrue([for k in ["DataErrorPolicy", "DataTruncationErrorPolicy", "TableErrorPolicy"] :
      jsondecode(aws_dms_replication_task.migrate.replication_task_settings).ErrorBehavior[k] == "STOP_TASK"])
    )
    error_message = "Validation and logging on; data, truncation and table errors stop the task instead of being skipped."
  }
}

run "migrate_task_runs_the_repo_sql_in_the_vpc" {
  command = apply

  assert {
    condition = (
      aws_ecs_task_definition.migrate.family == "wikijs-migrate" &&
      one(aws_ecs_task_definition.migrate.runtime_platform).cpu_architecture == "ARM64" &&
      jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].image == "111122223333.dkr.ecr.us-west-2.amazonaws.com/wikijs@sha256:024eb003b62eb57001bac7d69abb3ee4ee2e7006141f620115a7a933c6acacca"
    )
    error_message = "The migrate task runs the mirrored Wiki.js image (its pg driver) on ARM64."
  }

  assert {
    condition = alltrue([for name, file_name in {
      PREPARE_SQL = "migrate-prepare.sql", FINALIZE_SQL = "migrate-finalize.sql",
      SYNC_SEQUENCES_SQL = "sync-sequences.sql", COUNTS_SQL = "table-counts.sql" } :
      one([for e in jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].environment : e.value if e.name == name]) ==
      file("${path.module}/../../../scripts/${file_name}")
    ])
    error_message = "The task must run the SQL files from scripts/ as they are (the files tests/migrate_sql_test.sh tests)."
  }

  assert {
    condition = (
      [for s in jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].secrets : s.name] == ["MASTER_USER", "MASTER_PASS", "DMS_PASS"] &&
      data.aws_iam_policy_document.migrate_execution.statement[3].resources == toset([
        "arn:aws:secretsmanager:us-west-2:111122223333:secret:rds!db-test", aws_secretsmanager_secret.target.arn,
      ])
    )
    error_message = "ECS injects only the RDS master and DMS target secrets, and may read nothing else."
  }

  assert {
    condition = (
      output.migrate_task.subnets == ["subnet-app-a", "subnet-app-b"] &&
      output.migrate_task.security_groups == ["sg-app"] &&
      output.migrate_task.container == "migrate"
    )
    error_message = "The task runs in the private-app subnets with the app SG, the only SG besides DMS that RDS admits."
  }
}
