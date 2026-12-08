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
  description = "Registered domain; the hosted zone comes from the foundation stack."
  type        = string
  default     = "chaujason.dev"
}

variable "az" {
  description = "AZ of the single public subnet. The legacy box is deliberately not HA."
  type        = string
  default     = "us-west-2a"
}

variable "vpc_cidr" {
  description = "Legacy VPC CIDR. Must not overlap the target VPC (10.20.0.0/16), or peering fails."
  type        = string
  default     = "10.10.0.0/16"
}

variable "target_data_cidrs" {
  description = "Target private-data subnets (DMS) allowed to reach Postgres over peering. Must match infra/target/network: cidrsubnet(10.20.0.0/16, 8, 20 + AZ index)."
  type        = list(string)
  default     = ["10.20.20.0/24", "10.20.21.0/24"]
}

variable "instance_type" {
  description = "Graviton: every pinned image in legacy/docker-compose.yml is a linux/arm64 digest."
  type        = string
  default     = "t4g.small"

  validation {
    condition     = startswith(var.instance_type, "t4g.")
    error_message = "The compose file pins linux/arm64 digests, so use a t4g instance."
  }
}

variable "acme_ca" {
  description = "Let's Encrypt CA for Caddy: staging in dev, production for the rehearsal and video (ADR-001)."
  type        = string
  default     = "staging"

  validation {
    condition     = contains(["staging", "production"], var.acme_ca)
    error_message = "acme_ca must be staging or production."
  }
}

variable "compose_version" {
  description = "docker compose plugin release installed on the host (AL2023 does not package it)."
  type        = string
  default     = "v5.8.1"
}

variable "compose_sha256" {
  description = "SHA-256 of docker-compose-linux-aarch64 for compose_version (from the release's .sha256 asset)."
  type        = string
  default     = "e169103deb35aa6633a78eca0a2a0658275d573dd689a33c839c71badfa00cce"
}
