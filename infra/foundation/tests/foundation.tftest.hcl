# Offline unit tests: mock providers, no AWS calls. Run with `make test`.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  # Valid-looking ARNs, since resources that consume them validate the format.
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-west-2:123456789012:wikijs-alerts" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock-bucket" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_ecr_repository" {
    defaults = { arn = "arn:aws:ecr:us-west-2:123456789012:repository/wikijs" }
  }
  mock_resource "aws_cloudtrail" {
    defaults = { arn = "arn:aws:cloudtrail:us-west-2:123456789012:trail/wikijs-aws-migration" }
  }
  mock_resource "aws_backup_vault" {
    defaults = { arn = "arn:aws:backup:us-west-2:123456789012:backup-vault:wikijs" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

variables {
  hosted_zone_id = "Z0000000000TEST"
  alert_email    = "alerts@example.com"
}

# The zone is imported, and mock providers can't import: override it instead.
override_resource {
  target = aws_route53_zone.main
  values = {
    zone_id      = "Z0000000000TEST"
    name_servers = ["ns-1.example.", "ns-2.example."]
  }
}

override_resource {
  target = aws_acm_certificate.wiki
  values = {
    arn = "arn:aws:acm:us-east-1:123456789012:certificate/wiki"
    domain_validation_options = [{
      domain_name           = "wiki.chaujason.dev"
      resource_record_name  = "_a.wiki.chaujason.dev."
      resource_record_type  = "CNAME"
      resource_record_value = "_a.acm-validations.aws."
    }]
  }
}

override_resource {
  target = aws_acm_certificate.origin
  values = {
    arn = "arn:aws:acm:us-west-2:123456789012:certificate/origin"
    domain_validation_options = [{
      domain_name           = "origin-wiki.chaujason.dev"
      resource_record_name  = "_b.origin-wiki.chaujason.dev."
      resource_record_type  = "CNAME"
      resource_record_value = "_b.acm-validations.aws."
    }]
  }
}

run "certificates" {
  command = apply

  assert {
    condition     = aws_acm_certificate.wiki.domain_name == "wiki.chaujason.dev" && aws_acm_certificate.wiki.validation_method == "DNS"
    error_message = "CloudFront cert must be wiki.chaujason.dev with DNS validation."
  }

  assert {
    condition     = aws_acm_certificate.origin.domain_name == "origin-wiki.chaujason.dev" && aws_acm_certificate.origin.validation_method == "DNS"
    error_message = "ALB cert must be origin-wiki.chaujason.dev with DNS validation."
  }

  assert {
    condition     = length(aws_route53_record.cert_validation) == 2
    error_message = "Expected one validation record per certificate."
  }
}

run "ecr" {
  command = plan

  assert {
    condition     = aws_ecr_repository.wikijs.name == "wikijs" && aws_ecr_repository.wikijs.image_scanning_configuration[0].scan_on_push
    error_message = "ECR repo wikijs must scan on push."
  }

  assert {
    condition     = jsondecode(aws_ecr_lifecycle_policy.wikijs.policy).rules[0].selection.countNumber == 5
    error_message = "ECR lifecycle must keep the last 5 images."
  }
}

run "cloudtrail" {
  command = plan

  assert {
    condition     = aws_cloudtrail.main.event_selector[0].include_management_events && aws_cloudtrail.main.is_multi_region_trail && aws_cloudtrail.main.enable_log_file_validation
    error_message = "Trail must log management events, multi-region, with log file validation."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.cloudtrail.block_public_acls,
      aws_s3_bucket_public_access_block.cloudtrail.block_public_policy,
      aws_s3_bucket_public_access_block.cloudtrail.ignore_public_acls,
      aws_s3_bucket_public_access_block.cloudtrail.restrict_public_buckets,
    ])
    error_message = "CloudTrail bucket must block all public access."
  }
}

run "caddy_bucket" {
  command = plan

  assert {
    condition     = aws_s3_bucket.caddy.bucket == "wikijs-aws-migration-caddy-123456789012"
    error_message = "Caddy bucket name must be per-account and match infra/legacy's IAM policy."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.caddy.block_public_acls,
      aws_s3_bucket_public_access_block.caddy.block_public_policy,
      aws_s3_bucket_public_access_block.caddy.ignore_public_acls,
      aws_s3_bucket_public_access_block.caddy.restrict_public_buckets,
    ])
    error_message = "Caddy bucket holds private keys: it must block all public access."
  }

  assert {
    condition     = aws_s3_bucket_versioning.caddy.versioning_configuration[0].status == "Enabled"
    error_message = "Caddy bucket must be versioned, so a bad sync can be rolled back."
  }

  assert {
    condition = (
      data.aws_iam_policy_document.caddy_bucket.statement[0].effect == "Deny" &&
      tolist(data.aws_iam_policy_document.caddy_bucket.statement[0].condition)[0].variable == "aws:SecureTransport"
    )
    error_message = "Caddy bucket policy must deny non-TLS access."
  }

  assert {
    condition     = length(aws_s3_bucket_lifecycle_configuration.caddy.rule[0].expiration) == 0
    error_message = "Current Caddy objects (the certificates) must never expire."
  }
}

run "endpoint_budget" {
  command = plan

  assert {
    condition     = aws_budgets_budget.vpc_endpoints.limit_amount == "5" && aws_budgets_budget.vpc_endpoints.time_unit == "MONTHLY"
    error_message = "VPC endpoint budget must be $5/month."
  }

  assert {
    condition = (
      contains([for f in aws_budgets_budget.vpc_endpoints.cost_filter : f.name], "TagKeyValue") &&
      contains(flatten([for f in aws_budgets_budget.vpc_endpoints.cost_filter : f.values if f.name == "UsageType"]), "USW2-VpcEndpoint-Hours")
    )
    error_message = "Budget must filter on the project tag AND VPC endpoint usage types."
  }
}

run "dms_roles" {
  command = plan

  assert {
    condition     = aws_iam_role.dms_vpc.name == "dms-vpc-role" && aws_iam_role.dms_cloudwatch_logs.name == "dms-cloudwatch-logs-role"
    error_message = "DMS service roles must use the exact names DMS looks up."
  }
}

run "backup_role" {
  command = plan

  assert {
    condition     = aws_iam_role.backup.name == "wikijs-backup"
    error_message = "The restore drill's backup role name changed."
  }

  assert {
    condition = toset([for a in aws_iam_role_policy_attachment.backup : a.policy_arn]) == toset([
      "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup",
      "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForRestores",
    ])
    error_message = "The backup role must carry exactly AWS Backup's backup and restores policies."
  }

  assert {
    condition     = aws_backup_vault.main.name == "wikijs"
    error_message = "backup-now and restore-drill expect the vault named wikijs."
  }
}

run "github_plan_role" {
  command = plan

  assert {
    condition     = aws_iam_role.github_plan.name == "wikijs-github-plan"
    error_message = "CI plan role name changed."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.github_plan_read_only.policy_arn == "arn:aws:iam::aws:policy/ReadOnlyAccess"
    error_message = "CI plan role must be read-only."
  }

  assert {
    condition = flatten([
      for c in data.aws_iam_policy_document.github_plan_assume.statement[0].condition : tolist(c.values)
      if c.variable == "token.actions.githubusercontent.com:sub"
    ]) == ["repo:chateauJ@102707406/wikijs-aws-migration@1484999596:pull_request"]
    error_message = "Trust must be limited to pull_request runs of this repo."
  }
}
