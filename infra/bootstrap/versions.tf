# Bootstrap uses LOCAL state on purpose: it creates the bucket every other stack
# stores its state in. Keep infra/bootstrap/terraform.tfstate safe (it is gitignored).
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      project = "wikijs-aws-migration"
      env     = var.env
      owner   = "jason"
    }
  }
}
