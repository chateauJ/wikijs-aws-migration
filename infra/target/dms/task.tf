# One full-load-and-CDC task: legacy -> RDS, every Wiki.js table in schema public. Created
# stopped. `make migrate-start` parks Wiki.js, runs scripts/migrate-prepare.sql on RDS and
# then starts (or reloads) it; `make migrate-stop` stops it and finishes RDS.

locals {
  # brute and sessions are runtime state that Wiki.js's libraries create at a normal boot,
  # not its migrations, so they don't exist on RDS before the load (Wiki.js only ran there in
  # setup mode), and brute has no primary key for CDC. RDS gets fresh ones when Wiki.js first
  # runs on it. scripts/table-counts.sql leaves the same two out.
  excluded_tables = ["brute", "sessions"]

  # In limited LOB mode DMS reserves LobMaxSize for every LOB column of every row, and its
  # stream buffers must hold that. AWS's sizing rule (stream buffer task settings): max LOB size
  # x LOB columns x stream buffers x tables loading in parallel x 3, here with DMS's UTF-8
  # storage factor of 4 bytes per character (its task log reports it). At the 8 MB default the
  # first live full load stalled with the rows read and nothing written, one CPU spinning (#9).
  # pages is the widest table: content, render, toc, extra (migrate_sql_test.sh keeps this honest).
  max_lob_columns       = 4
  stream_buffer_count   = 3
  stream_buffer_size_mb = ceil(var.lob_max_size_kb / 1024 * 4 * local.max_lob_columns * local.stream_buffer_count * var.max_full_load_subtasks * 3)

  table_mappings = {
    rules = concat(
      [{
        rule-type      = "selection"
        rule-id        = "1"
        rule-name      = "wikijs-tables"
        object-locator = { schema-name = "public", table-name = "%" }
        rule-action    = "include"
      }],
      [for i, t in local.excluded_tables : {
        rule-type      = "selection"
        rule-id        = tostring(i + 2)
        rule-name      = "exclude-${t}"
        object-locator = { schema-name = "public", table-name = t }
        rule-action    = "exclude"
      }],
    )
  }

  task_settings = {
    TargetMetadata = {
      SupportLobs        = true
      FullLobMode        = false
      LimitedSizeLobMode = true # DMS's recommendation; the cap is enforced (see the source endpoint)
      LobMaxSize         = var.lob_max_size_kb
    }
    FullLoadSettings = {
      # Wiki.js created the tables (with keys, defaults and sequences) at its first boot, and
      # migrate-prepare.sql empties them in one statement. DMS's TRUNCATE_BEFORE_LOAD
      # truncates table by table, which the foreign keys between Wiki.js tables refuse.
      TargetTablePrepMode = "DO_NOTHING"
      CommitRate          = var.commit_rate
      MaxFullLoadSubTasks = var.max_full_load_subtasks
    }
    StreamBufferSettings = {
      StreamBufferCount        = local.stream_buffer_count
      StreamBufferSizeInMB     = local.stream_buffer_size_mb
      CtrlStreamBufferSizeInMB = 5 # DMS's default, stated so the block doesn't drift in plans
    }
    # Apply-exceptions and validation-failure tables in their own schema (migrate-prepare.sql
    # creates it), out of Wiki.js's way.
    ControlTablesSettings = { ControlSchema = "awsdms" }
    ValidationSettings = {
      EnableValidation = true # row by row on keyed tables; table-counts.sql checks the LOBs
    }
    # A migration has to be exact: stop on a data or table error instead of logging it and
    # carrying on without that row or table.
    ErrorBehavior = {
      DataErrorPolicy           = "STOP_TASK"
      DataTruncationErrorPolicy = "STOP_TASK"
      TableErrorPolicy          = "STOP_TASK"
      FailOnNoTablesCaptured    = true
    }
    Logging = { EnableLogging = true } # to the dms-tasks-<instance> group (instance.tf)
  }
}

resource "aws_dms_replication_task" "migrate" {
  replication_task_id       = "${local.name}-migrate"
  migration_type            = "full-load-and-cdc"
  replication_instance_arn  = aws_dms_replication_instance.main.replication_instance_arn
  source_endpoint_arn       = aws_dms_endpoint.source.endpoint_arn
  target_endpoint_arn       = aws_dms_endpoint.target.endpoint_arn
  table_mappings            = jsonencode(local.table_mappings)
  replication_task_settings = jsonencode(local.task_settings)

  # `make migrate-start` starts it, after Wiki.js is parked and RDS is prepared.
  start_replication_task = false

  depends_on = [aws_cloudwatch_log_group.tasks]
}
