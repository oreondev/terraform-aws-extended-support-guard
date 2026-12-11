variable "check_eks" {
  description = "Check EKS clusters in this region."
  type        = bool
  default     = true
}

variable "check_rds" {
  description = "Check RDS and Aurora DB instances (PostgreSQL and MySQL engines) in this region."
  type        = bool
  default     = true
}

variable "eks_cluster_names" {
  description = "EKS clusters to check. null checks every cluster in the region."
  type        = list(string)
  default     = null
}

variable "rds_instance_identifiers" {
  description = "RDS and Aurora DB instance identifiers to check. null checks every DB instance in the region."
  type        = list(string)
  default     = null
}

variable "warn_days" {
  description = "Warn when standard support ends within this many days."
  type        = number
  default     = 180
}

variable "fail_on" {
  description = <<-EOT
    When to stop the plan instead of only warning:
    "never" (warnings only), "extended_support" (anything already paying Extended Support or past it),
    or "ending_soon" (also anything leaving standard support within warn_days).
  EOT
  type        = string
  default     = "never"
  validation {
    condition     = contains(["never", "extended_support", "ending_soon"], var.fail_on)
    error_message = "fail_on must be never, extended_support or ending_soon."
  }
}

variable "as_of" {
  description = "Evaluate as if today were this date (YYYY-MM-DD), for what-if checks and tests. null means today."
  type        = string
  default     = null
  validation {
    condition     = var.as_of == null || can(regex("^\\d{4}-\\d{2}-\\d{2}$", var.as_of))
    error_message = "as_of must be YYYY-MM-DD."
  }
}
