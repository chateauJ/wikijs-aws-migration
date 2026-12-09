output "alb_dns_name" {
  value = aws_lb.main.dns_name
}

output "origin_hostname" {
  description = "CloudFront's origin domain (#8)."
  value       = aws_route53_record.origin.fqdn
}

output "origin_header" {
  description = "Custom header CloudFront (#8) must send to the origin."
  value       = { name = local.origin_header_name, value = random_password.origin_header.result }
  sensitive   = true
}

output "service" {
  description = "For `make target-status` and the task-replacement check."
  value = {
    cluster          = local.db.ecs_cluster_name
    service          = aws_ecs_service.wikijs.name
    target_group_arn = aws_lb_target_group.wikijs.arn
  }
}

output "min_tasks" {
  description = "Autoscaling minimum. `make migrate-start` parks the service at 0 for the DMS load (#9); `make migrate-stop` restores this."
  value       = var.min_tasks
}
