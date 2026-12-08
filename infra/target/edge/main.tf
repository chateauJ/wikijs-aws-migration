# Target edge layer (ADR-001 edge, ADR-002, Issue #8): CloudFront + WAF in front of the
# compute layer's ALB, and the `aws` weighted record for wiki.<domain> at weight 0, so public
# DNS keeps answering with `legacy` only until the cutover (#10) moves the weights.

data "aws_caller_identity" "current" {}

locals {
  state_bucket = "wikijs-aws-migration-tfstate-${data.aws_caller_identity.current.account_id}"
}

data "terraform_remote_state" "foundation" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "foundation/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "compute" {
  backend = "s3"
  config  = { bucket = local.state_bucket, key = "target/compute/terraform.tfstate", region = var.region }
}

locals {
  foundation = data.terraform_remote_state.foundation.outputs
  compute    = data.terraform_remote_state.compute.outputs

  site_host = "wiki.${var.domain}"
  origin_id = "alb"
}
