variable "region" {
  description = "Primary AWS region (ADR-001)."
  type        = string
  default     = "us-west-2"
}

variable "env" {
  description = "Value of the env tag. Foundation is shared by every session."
  type        = string
  default     = "shared"
}

variable "domain" {
  description = "Domain registered by hand in Route 53 (ADR-001)."
  type        = string
  default     = "chaujason.dev"
}

variable "hosted_zone_id" {
  description = "ID of the existing public hosted zone. The Makefile looks it up; Terraform imports it and never creates it."
  type        = string
}

variable "alert_email" {
  description = "Email that receives SNS alerts and budget notifications. Set it in terraform.tfvars (gitignored)."
  type        = string
  sensitive   = true
}

variable "endpoint_budget_usd" {
  description = "Monthly cap for VPC endpoint spend (ADR-001)."
  type        = number
  default     = 5
}

variable "github_oidc_repo_subject" {
  description = "Subject prefix GitHub puts in this repo's OIDC tokens. The repo uses immutable IDs (see `gh api repos/<owner>/<repo>/actions/oidc/customization/sub`), which survive renames and cannot be claimed by a recreated repo of the same name."
  type        = string
  default     = "repo:chateauJ@102707406/wikijs-aws-migration@1484999596"
}
