# Target DMS layer (ADR-001 migration row, ADR-002, Issue #9): a replication instance in the
# private-data subnets, a source endpoint on legacy Postgres over the peering link, a target
# endpoint on RDS, and one full-load-and-CDC task. Applied by `make target-up` when the
# legacy stack is up. Terraform creates the task stopped; `make migrate-start` parks Wiki.js,
# prepares RDS and starts it (see docs/notes/dms-migration.md).

data "aws_caller_identity" "current" {}

locals {
  state_bucket = "wikijs-aws-migration-tfstate-${data.aws_caller_identity.current.account_id}"
}

data "terraform_remote_state" "network" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "target/network/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "target/data/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "legacy" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "legacy/terraform.tfstate", region = var.region }
}

locals {
  network = data.terraform_remote_state.network.outputs
  db      = data.terraform_remote_state.data.outputs
  legacy  = data.terraform_remote_state.legacy.outputs

  # The RDS CA root that the data layer pins (its db_ca_cert output is the bare base64 body).
  rds_ca_pem = join("\n", concat(
    ["-----BEGIN CERTIFICATE-----"],
    regexall(".{1,64}", local.db.db_ca_cert),
    ["-----END CERTIFICATE-----", ""],
  ))

  ecr_repo_arn = "arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${local.name}"
}
