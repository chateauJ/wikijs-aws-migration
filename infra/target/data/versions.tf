terraform {
  required_version = ">= 1.11" # write-only arguments (secret_string_wo)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7" # ephemeral random_password
    }
  }

  # Partial config: bucket and region come from backend.hcl (see the Makefile).
  backend "s3" {
    key          = "target/data/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
