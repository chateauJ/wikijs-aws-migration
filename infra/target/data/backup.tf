# Daily AWS Backup of the DB, selected by tag, into the foundation vault (Issue #6). The
# vault is persistent because a vault holding recovery points can't be deleted; the plan,
# selection and role here are destroyed with the session.

locals {
  backup_tag_value = "${local.name}-rds-daily"
}

data "aws_backup_vault" "foundation" {
  name = var.backup_vault_name
}

resource "aws_backup_plan" "rds" {
  name = local.backup_tag_value

  rule {
    rule_name         = "daily"
    target_vault_name = data.aws_backup_vault.foundation.name
    schedule          = var.backup_schedule
    start_window      = 60
    completion_window = 180

    lifecycle {
      delete_after = var.backup_retention_days
    }
  }
}

data "aws_iam_policy_document" "backup_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "backup" {
  name               = "${local.name}-backup"
  assume_role_policy = data.aws_iam_policy_document.backup_assume.json
}

resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

# By tag: only the DB instance carries backup-plan = wikijs-rds-daily.
resource "aws_backup_selection" "rds" {
  name         = "${local.name}-rds"
  plan_id      = aws_backup_plan.rds.id
  iam_role_arn = aws_iam_role.backup.arn

  selection_tag {
    type  = "STRINGEQUALS"
    key   = "backup-plan"
    value = local.backup_tag_value
  }
}
