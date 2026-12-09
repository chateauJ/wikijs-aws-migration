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

variable "instance_class" {
  description = "Replication instance class. ADR-001 asks for the smallest; dms.t3.micro is no longer orderable in us-west-2, so it's dms.t3.small (checked 2026-12-09)."
  type        = string
  default     = "dms.t3.small"
}

variable "engine_version" {
  description = "DMS engine. 3.6.1 is the newest (3.5.4, the default, is deprecated on 2027-01-30); both support PostgreSQL 16."
  type        = string
  default     = "3.6.1"
}

variable "allocated_storage" {
  description = "Replication instance storage in GiB (task logs and cached changes; the wiki is a few MB)."
  type        = number
  default     = 20
}

variable "lob_max_size_kb" {
  description = <<-EOT
    Limited LOB mode cap, in KB, for text/json/bytea values (DMS's default, 32, is below the
    Wiki.js en locale strings and long page renders). A larger value fails the task
    (FailTasksOnLobTruncation) instead of truncating it. Full-load LOB memory is about
    lob_max_size_kb x commit_rate x LOB columns per table x max_full_load_subtasks, so
    raise it together with a lower commit_rate on a dms.t3.small (2 GiB).
  EOT
  type        = number
  default     = 128
}

variable "commit_rate" {
  description = "Rows DMS moves per batch in the full load (default 10000; lowered to bound LOB memory, see lob_max_size_kb)."
  type        = number
  default     = 500
}

variable "max_full_load_subtasks" {
  description = "Tables loaded in parallel (default 8; 2 is plenty for about 30 small tables and bounds LOB memory)."
  type        = number
  default     = 2
}
