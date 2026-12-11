output "hosted_zone_id" {
  value = aws_route53_zone.main.zone_id
}

output "name_servers" {
  description = "Should match `dig NS <domain> +short`."
  value       = aws_route53_zone.main.name_servers
}

output "wiki_certificate_arn" {
  description = "us-east-1 certificate for CloudFront (Issue #8)."
  value       = aws_acm_certificate_validation.wiki.certificate_arn
}

output "origin_certificate_arn" {
  description = "Regional certificate for the ALB (Issue #7)."
  value       = aws_acm_certificate_validation.origin.certificate_arn
}

output "ecr_repository_url" {
  value = aws_ecr_repository.wikijs.repository_url
}

output "cloudtrail_bucket" {
  value = aws_s3_bucket.cloudtrail.id
}

output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "backup_vault_name" {
  value = aws_backup_vault.main.name
}

output "backup_role_arn" {
  description = "Role the restore drill's on-demand backup job runs as (`make backup-now`, #22)."
  value       = aws_iam_role.backup.arn
}

output "github_plan_role_arn" {
  description = "Set as the AWS_PLAN_ROLE_ARN repository variable for the PR workflow."
  value       = aws_iam_role.github_plan.arn
}

output "caddy_bucket" {
  description = "Persistent store for the legacy host's Caddy data dir (Issue #3)."
  value       = aws_s3_bucket.caddy.id
}
