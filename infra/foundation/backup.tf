# Recovery points block vault deletion, so the vault lives in the persistent
# foundation stack. There's no backup plan: the weekly restore drill (ADR-001
# Amendment 2, #22) starts one on-demand job, `make backup-now`, whose recovery
# point expires after a day.
# No kms_key_arn: AWS Backup uses the AWS managed key aws/backup (ADR-001).
resource "aws_backup_vault" "main" {
  name = "wikijs"
}

# The role `make backup-now` passes to the on-demand job. The account's
# service-linked AWSServiceRoleForBackup can't be passed to a job, so this is
# its own role. The restore itself is Terraform's (infra/target/data
# restore_snapshot_identifier), but the restores policy is attached too, so a
# console or CLI restore of the same recovery point works as well.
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
  name               = "wikijs-backup"
  assume_role_policy = data.aws_iam_policy_document.backup_assume.json
}

resource "aws_iam_role_policy_attachment" "backup" {
  for_each = toset([
    "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup",
    "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForRestores",
  ])

  role       = aws_iam_role.backup.name
  policy_arn = each.value
}
