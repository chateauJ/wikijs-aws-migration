output "vpc_id" {
  description = "Read by `make target-up` to peer the target VPC with this one."
  value       = aws_vpc.legacy.id
}

output "vpc_cidr" {
  value = aws_vpc.legacy.cidr_block
}

output "instance_id" {
  description = "For `aws ssm start-session --target <id>`."
  value       = aws_instance.host.id
}

output "public_ip" {
  value = aws_eip.host.public_ip
}

output "db_host" {
  description = "Postgres source address for DMS (#9): the host's private IP, reached over peering."
  value       = aws_network_interface.host.private_ip
}

output "db_port" {
  value = 5432
}

output "db_name" {
  value = "wiki"
}

output "dms_secret_arn" {
  description = "Legacy Postgres login for the DMS source endpoint (#9)."
  value       = aws_secretsmanager_secret.db["dms"].arn
}

output "site_url" {
  value = "https://${local.site_host}"
}

output "admin_secret_arn" {
  description = "The Wiki.js administrator login ({username, password}) that `make seed` (#4) uses."
  value       = aws_secretsmanager_secret.wiki_admin.arn
}
