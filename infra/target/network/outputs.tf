output "vpc_id" {
  value = aws_vpc.main.id
}

output "vpc_cidr" {
  value = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "ALB subnets."
  value       = [for az in var.azs : aws_subnet.public[az].id]
}

output "app_subnet_ids" {
  description = "Fargate subnets."
  value       = [for az in var.azs : aws_subnet.app[az].id]
}

output "data_subnet_ids" {
  description = "RDS and DMS subnets."
  value       = [for az in var.azs : aws_subnet.data[az].id]
}

output "security_group_ids" {
  description = "Security groups for the later layers to attach."
  value = {
    alb       = aws_security_group.alb.id
    app       = aws_security_group.app.id
    rds       = aws_security_group.rds.id
    dms       = aws_security_group.dms.id
    endpoints = aws_security_group.endpoints.id
  }
}

output "legacy_peering_id" {
  description = "Peering connection to the legacy VPC, or null when not peered."
  value       = local.peer_legacy ? aws_vpc_peering_connection.legacy[0].id : null
}
