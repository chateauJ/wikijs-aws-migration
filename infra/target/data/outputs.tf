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

output "master_secret_arn" {
  description = "RDS-managed master secret (DMS target endpoint, #9)."
  value       = aws_db_instance.main.master_user_secret[0].secret_arn
}

output "app_secret_arn" {
  description = "Wiki.js login {username, password}, injected into the task definition (#7)."
  value       = aws_secretsmanager_secret.app.arn
}

output "db_bootstrap_result" {
  description = "What the db-bootstrap Lambda reported (no secret values)."
  value       = jsondecode(aws_lambda_invocation.db_bootstrap.result)
}
