terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  # Partial config: bucket and region come from backend.hcl (see the Makefile).
  backend "s3" {
    key          = "target/compute/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
