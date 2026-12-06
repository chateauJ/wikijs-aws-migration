# Bootstrap creates the bucket every stack stores its state in, including its own.
# On a fresh account `make bootstrap` applies once with a temporary local-backend
# override, then migrates the state into the bucket it just created.
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial config: bucket and region come from backend.hcl (see the Makefile).
  backend "s3" {
    key          = "bootstrap/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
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
