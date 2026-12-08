# Target data layer (ADR-001, Issue #6): single-AZ RDS PostgreSQL in the private-data
# subnets, reachable only through the `wikijs-rds` security group from the network layer.

data "aws_caller_identity" "current" {}

# Same bucket naming as infra/bootstrap and `make backend`.
data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = "wikijs-aws-migration-tfstate-${data.aws_caller_identity.current.account_id}"
    key    = "target/network/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "foundation" {
  backend = "s3"
  config = {
    bucket = "wikijs-aws-migration-tfstate-${data.aws_caller_identity.current.account_id}"
    key    = "foundation/terraform.tfstate"
    region = var.region
  }
}

locals {
  network    = data.terraform_remote_state.network.outputs
  foundation = data.terraform_remote_state.foundation.outputs

  # The CA that signs the instance's certificate (pinned below), and its us-west-2 root from
  # https://truststore.pki.rds.amazonaws.com/us-west-2/us-west-2-bundle.pem (SHA-256
  # 86:E2:2F:41:...:4A:BE). Wiki.js's DB_SSL_CA takes one certificate's base64 body.
  rds_ca_identifier = "rds-ca-rsa2048-g1"
  rds_ca_body       = replace(file("${path.module}/rds-ca/us-west-2-${local.rds_ca_identifier}.pem"), "/-----[A-Z ]+-----|\\s/", "")
}

resource "aws_db_subnet_group" "main" {
  name        = local.name
  description = "Wiki.js RDS: private-data subnets"
  subnet_ids  = local.network.data_subnet_ids
}

# RDS sends the postgresql log here; managing the group gives it retention and tags, and
# `make down` removes it (RDS would otherwise leave an untagged group behind).
resource "aws_cloudwatch_log_group" "postgresql" {
  name              = "/aws/rds/instance/${local.name}/postgresql"
  retention_in_days = 7

  #checkov:skip=CKV_AWS_158:AWS managed encryption (ADR-001 footnote 1).
  #checkov:skip=CKV_AWS_338:Dev logs; 7 days is enough and the layer is destroyed per session.
}

resource "aws_db_instance" "main" {
  identifier     = local.name
  engine         = "postgres"
  engine_version = var.postgres_major # major only: RDS picks the default minor, and minor upgrades stay automatic
  instance_class = var.instance_class

  allocated_storage = var.allocated_storage
  storage_type      = "gp3"
  storage_encrypted = true # no kms_key_id, so the AWS managed aws/rds key (ADR-001)

  db_name                     = var.db_name
  username                    = "wikiadmin"
  manage_master_user_password = true # RDS-managed secret; the password never enters Terraform

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [local.network.security_group_ids.rds]
  publicly_accessible    = false
  multi_az               = false                   # ADR-001: single-AZ is the dev/demo trade-off
  ca_cert_identifier     = local.rds_ca_identifier # must match the CA the tasks verify against

  # Weekly restore drill (ADR-001 Amendment 2, #22): `make restore-drill` applies with
  # -var restore_snapshot_identifier=<recovery point ARN>. The attribute forces replacement,
  # so this instance is destroyed and created again from the snapshot, with the same
  # identifier and endpoint. It's optional+computed: a later plain apply (variable null)
  # keeps the value in state and plans no change, so the restored DB is left alone.
  snapshot_identifier = var.restore_snapshot_identifier

  # RDS's own automated backups are kept at the 1-day minimum and deleted with the
  # instance, so nothing outlives `make down` (no daily AWS Backup plan: Amendment 2).
  backup_retention_period  = 1
  delete_automated_backups = true
  copy_tags_to_snapshot    = true

  skip_final_snapshot       = !var.final_snapshot
  final_snapshot_identifier = var.final_snapshot ? "${local.name}-final-${var.snapshot_suffix}" : null
  deletion_protection       = false

  auto_minor_version_upgrade          = true
  iam_database_authentication_enabled = true
  enabled_cloudwatch_logs_exports     = ["postgresql"]
  apply_immediately                   = true

  tags = { Name = local.name }

  depends_on = [aws_cloudwatch_log_group.postgresql]

  #checkov:skip=CKV_AWS_157:Single-AZ by design for dev/demo (ADR-001); Multi-AZ is the production recommendation.
  #checkov:skip=CKV_AWS_293:Destroyed every session by `make down`; deletion protection would block that.
  #checkov:skip=CKV_AWS_118:Enhanced monitoring needs an extra role and costs money; CloudWatch basic metrics suffice for dev.
  #checkov:skip=CKV_AWS_353:Performance Insights is out of scope for the dev/demo instance.
  #checkov:skip=CKV_AWS_354:Performance Insights is not enabled (see CKV_AWS_353).
  #checkov:skip=CKV2_AWS_30:Query logging needs a custom parameter group; out of scope for Issue #6.
}
