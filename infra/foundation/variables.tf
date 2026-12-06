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

variable "github_repo" {
  description = "GitHub repository (owner/name) whose pull-request workflows may assume the plan role."
  type        = string
  default     = "chateauJ/wikijs-aws-migration"
}
