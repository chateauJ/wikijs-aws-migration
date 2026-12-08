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

variable "postgres_major" {
  description = "PostgreSQL major version. Legacy (#3) pins the same major so DMS (#9) moves data between like versions."
  type        = string
  default     = "16"
}

variable "instance_class" {
  description = "RDS instance class (ADR-001: db.t4g.micro)."
  type        = string
  default     = "db.t4g.micro"
}

variable "allocated_storage" {
  description = "gp3 storage in GiB (20 is the RDS minimum)."
  type        = number
  default     = 20
}

variable "db_name" {
  description = "Database Wiki.js uses."
  type        = string
  default     = "wiki"
}

variable "app_username" {
  description = "Least-privilege login Wiki.js connects as; the db-bootstrap task creates it."
  type        = string
  default     = "wikijs"
}

variable "final_snapshot" {
  description = "Take a final snapshot when the DB is destroyed. Off by default (ADR-001: no overnight snapshots); `make down SNAPSHOT=1` turns it on just before destroy."
  type        = bool
  default     = false
}

variable "snapshot_suffix" {
  description = "Suffix for the final snapshot name, so repeated SNAPSHOT=1 runs don't collide. `make down` passes a UTC timestamp."
  type        = string
  default     = "manual"
}

variable "restore_snapshot_identifier" {
  description = "Snapshot or AWS Backup recovery point ARN to restore from (weekly restore drill, ADR-001 Amendment 2). Pass ONLY with -var from `make restore-drill`; never set it in tfvars. Default null = a fresh, empty DB."
  type        = string
  default     = null
}

variable "wikijs_digest" {
  description = "Digest of the mirrored Wiki.js image in the foundation ECR repo. The Makefile exports WIKIJS_DIGEST as TF_VAR_wikijs_digest (the pin lives there)."
  type        = string

  validation {
    condition     = can(regex("^sha256:[0-9a-f]{64}$", var.wikijs_digest))
    error_message = "wikijs_digest must look like sha256:<64 hex characters>."
  }
}

variable "app_password_version" {
  description = "Bump to write a new generated app password (write-only, so Terraform only re-sends it when this changes); then run `make db-bootstrap`."
  type        = number
  default     = 1
}
