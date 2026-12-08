locals {
  name = "wikijs-legacy"

  default_tags = {
    project = "wikijs-aws-migration"
    env     = var.env
    owner   = "jason"
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = local.default_tags
  }
}
