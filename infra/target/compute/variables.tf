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

variable "min_tasks" {
  description = "Minimum (and initial) Wiki.js tasks: 1 in dev, 2 for the rehearsal and video (ADR-001). `make target-up MIN_TASKS=2`."
  type        = number
  default     = 1

  validation {
    condition     = var.min_tasks >= 1 && var.min_tasks <= 3
    error_message = "min_tasks must be between 1 and 3 (max_tasks is 3)."
  }
}

variable "max_tasks" {
  description = "Autoscaling ceiling (ADR-001: 3)."
  type        = number
  default     = 3
}

variable "cpu_target" {
  description = "Target-tracking goal for average service CPU, in percent."
  type        = number
  default     = 60
}

variable "task_cpu" {
  description = "Fargate task CPU units. 512 leaves room for renders and first-boot migrations (spike, #7)."
  type        = number
  default     = 512
}

variable "task_memory" {
  description = "Fargate task memory in MiB (Wiki.js idles at ~250 MiB; renders fork a child process)."
  type        = number
  default     = 1024
}

variable "enable_ecs_exec" {
  description = "Allow `aws ecs execute-command` into tasks. Needs the network layer's ssm endpoints (`make target-up ECS_EXEC=1`)."
  type        = bool
  default     = false
}
