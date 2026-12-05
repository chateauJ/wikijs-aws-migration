# Recovery points block vault deletion, so the vault lives in the persistent
# foundation stack; Issue #6 adds the RDS backup plan that targets it.
# No kms_key_arn: AWS Backup uses the AWS managed key aws/backup (ADR-001).
resource "aws_backup_vault" "main" {
  name = "wikijs"
}
