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

variable "azs" {
  description = "The two AZs the VPC spans (ADR-001)."
  type        = list(string)
  default     = ["us-west-2a", "us-west-2b"]

  validation {
    condition     = length(var.azs) == 2
    error_message = "ADR-001 uses exactly 2 AZs."
  }
}

variable "vpc_cidr" {
  description = "Target VPC CIDR. Must not overlap the legacy VPC (10.10.0.0/16), or peering fails."
  type        = string
  default     = "10.20.0.0/16"
}

variable "endpoint_az_count" {
  description = "AZs that get an interface endpoint ENI: 1 for dev sessions, 2 for demo day. Each endpoint costs about $0.01/hour per AZ, so this is the main cost lever (ADR-001)."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2], var.endpoint_az_count)
    error_message = "endpoint_az_count must be 1 (dev) or 2 (demo)."
  }
}

variable "enable_ecs_exec" {
  description = "Add the ssm and ssmmessages interface endpoints that ECS Exec needs (2 more endpoints, about $0.02/hour per AZ)."
  type        = bool
  default     = false
}

variable "legacy_vpc_id" {
  description = "Legacy VPC to peer with, for DMS (ADR-001). Empty = no peering; `make target-up` fills it from the legacy stack's output."
  type        = string
  default     = ""
}
