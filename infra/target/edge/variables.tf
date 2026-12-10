variable "region" {
  description = "Primary AWS region (ADR-001)."
  type        = string
  default     = "us-west-2"
}

variable "env" {
  description = "Value of the env tag (dev, rehearsal, demo)."
  type        = string
  default     = "dev"
}

variable "domain" {
  description = "Apex domain; its hosted zone is imported in foundation, never created."
  type        = string
  default     = "chaujason.dev"
}

variable "rate_limit" {
  description = "WAF rate-based rule: requests per client IP per 5 minutes before it is blocked. WAF counts edge cache hits too, and one Wiki.js page load is about 30 requests."
  type        = number
  default     = 2000

  validation {
    condition     = var.rate_limit >= 100 && var.rate_limit <= 2000000000
    error_message = "rate_limit must be between 100 (the WAF minimum) and 2,000,000,000."
  }
}

variable "aws_weight" {
  description = "Weight of the `aws` record at create. Later changes are ignored: `make cutover`/`make rollback` (#10) own the weight."
  type        = number
  default     = 0

  validation {
    condition     = var.aws_weight >= 0 && var.aws_weight <= 255
    error_message = "Route 53 weights are 0-255."
  }
}
