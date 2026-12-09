output "replication_task_arn" {
  description = "Started and stopped by `make migrate-start` / `make migrate-stop`."
  value       = aws_dms_replication_task.migrate.replication_task_arn
}

output "replication_instance_id" {
  description = "Dimension of the AWS/DMS CDC latency metrics (`make migrate-status`)."
  value       = aws_dms_replication_instance.main.replication_instance_id
}

output "replication_instance_arn" {
  value = aws_dms_replication_instance.main.replication_instance_arn
}

output "endpoint_arns" {
  description = "Connection-tested by `make migrate-start` before the task starts."
  value = {
    source = aws_dms_endpoint.source.endpoint_arn
    target = aws_dms_endpoint.target.endpoint_arn
  }
}

output "task_log_group" {
  value = aws_cloudwatch_log_group.tasks.name
}

output "migrate_task" {
  description = "What scripts/run-task.sh needs to run the wikijs-migrate task (same shape as the data layer's db_bootstrap)."
  value = {
    cluster         = local.db.ecs_cluster_name
    task_definition = aws_ecs_task_definition.migrate.arn
    container       = "migrate"
    subnets         = local.network.app_subnet_ids
    security_groups = [local.network.security_group_ids.app]
    log_group       = aws_cloudwatch_log_group.migrate.name
    log_prefix      = "migrate"
  }
}
