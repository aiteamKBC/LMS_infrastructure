# Independent rollout switches. Defaults retain the existing operational profile.
variable "idle_efficiency" {
  type = object({
    coalesce_worker_reads = optional(bool, false)
    batch_load_metrics    = optional(bool, false)
    health_check_seconds  = optional(number, 10)
    night_scale_in        = optional(number, 300)
    db_activity_until     = optional(number, 0)
  })
  nullable    = false
  default     = {}
  description = "Opt in by stage after measuring the matching LMS image and capacity alarms."

  validation {
    condition     = contains([10, 15, 20, 30], var.idle_efficiency.health_check_seconds)
    error_message = "Choose 10, 15, 20 or 30 seconds so the unhealthy threshold spans a nominal minute."
  }

  validation {
    condition     = var.idle_efficiency.db_activity_until >= 0 && floor(var.idle_efficiency.db_activity_until) == var.idle_efficiency.db_activity_until
    error_message = "Use UTC epoch seconds or zero for the database activity diagnostic."
  }

  validation {
    condition     = contains([180, 240, 300], var.idle_efficiency.night_scale_in)
    error_message = "Use 180, 240 or 300 seconds for the night scale-in cooldown."
  }
}

locals {
  # All API and worker tasks receive the shared environment. The load
  # collector runs only in the multi-process server with LOAD_METRIC_SERVICE.
  idle_environment = merge(
    var.idle_efficiency.coalesce_worker_reads ? { LMS_IDLE_COALESCE = "true" } : {},
    var.idle_efficiency.batch_load_metrics ? { LMS_BATCH_LOAD_METRICS = "true" } : {},
    var.idle_efficiency.db_activity_until > 0 ? { LMS_DB_ACTIVITY_UNTIL = tostring(var.idle_efficiency.db_activity_until) } : {},
  )

  health_interval    = var.idle_efficiency.health_check_seconds
  unhealthy_checks   = 60 / local.health_interval
  night_scale_in_sec = var.idle_efficiency.night_scale_in
}
