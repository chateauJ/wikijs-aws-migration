# Target compute layer (ADR-001, Issue #7): Wiki.js on ECS Fargate in the private-app
# subnets behind an internet-facing ALB that only CloudFront can reach (prefix list on the
# ALB SG, plus a secret header the listener checks). The ECS cluster lives in the data layer,
# because the db-bootstrap task has to run in it before this layer's service starts.

data "aws_caller_identity" "current" {}

locals {
  state_bucket = "wikijs-aws-migration-tfstate-${data.aws_caller_identity.current.account_id}"
}

data "terraform_remote_state" "foundation" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "foundation/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "network" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "target/network/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "target/data/terraform.tfstate", region = var.region }
}

locals {
  foundation = data.terraform_remote_state.foundation.outputs
  network    = data.terraform_remote_state.network.outputs
  db         = data.terraform_remote_state.data.outputs

  origin_hostname = "origin-wiki.${var.domain}"
  container_name  = "wikijs"
  container_port  = 3000
  ecr_repo_arn    = "arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${local.name}"
}
