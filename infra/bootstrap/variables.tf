variable "region" {
  description = "AWS region for the state bucket."
  type        = string
  default     = "us-west-2"
}

variable "env" {
  description = "Value of the env tag."
  type        = string
  default     = "shared"
}
