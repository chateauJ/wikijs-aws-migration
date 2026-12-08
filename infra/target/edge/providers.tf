locals {
  name = "wikijs"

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

# A CLOUDFRONT-scope web ACL, and CloudFront's log delivery source, must live in us-east-1.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = local.default_tags
  }
}
