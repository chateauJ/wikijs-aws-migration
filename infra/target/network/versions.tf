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
    key          = "target/network/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
