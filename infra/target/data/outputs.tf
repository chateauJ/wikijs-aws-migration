output "db_address" {
  description = "RDS endpoint hostname."
  value       = aws_db_instance.main.address
}

output "db_port" {
  value = aws_db_instance.main.port
}

output "db_name" {
  value = var.db_name
}

output "db_instance_id" {
  value = aws_db_instance.main.identifier
}

output "db_instance_arn" {
  description = "What `make backup-now` backs up (restore drill, #22)."
  value       = aws_db_instance.main.arn
}

output "master_secret_arn" {
  description = "RDS-managed master secret (DMS target endpoint, #9)."
  value       = aws_db_instance.main.master_user_secret[0].secret_arn
}

output "app_secret_arn" {
  description = "Wiki.js login {username, password}, injected into the task definition (#7)."
  value       = aws_secretsmanager_secret.app.arn
}

output "db_ca_cert" {
  description = "Base64 body of the RDS CA root the tasks verify against (Wiki.js DB_SSL_CA)."
  value       = local.rds_ca_body
}

output "ecs_cluster_name" {
  description = "Cluster for the db-bootstrap task and the Wiki.js service (#7)."
  value       = aws_ecs_cluster.main.name
}

output "wikijs_image" {
  description = "Mirrored image by digest (foundation ECR repo)."
  value       = local.wikijs_image
}

output "db_bootstrap" {
  description = "What `make db-bootstrap` needs to run the one-off task."
  value = {
    cluster         = aws_ecs_cluster.main.name
    task_definition = aws_ecs_task_definition.bootstrap.arn
    container       = "db-bootstrap"
    subnets         = local.network.app_subnet_ids
    security_groups = [local.network.security_group_ids.app]
    log_group       = aws_cloudwatch_log_group.bootstrap.name
    log_prefix      = "db-bootstrap"
  }
}
