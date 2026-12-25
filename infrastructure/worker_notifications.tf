# Enable only after deploying the compatible image, running the LMS migrations
# and verifying Graph subscriptions. The existing web, day/night and coach jobs
# inherit app_environment. Only the dedicated session task changes its command.
variable "worker_notifications_enabled" {
  type        = bool
  default     = false
  nullable    = false
  description = "Use committed wake signals, stored deadlines and the session scheduler."
}

variable "worker_notification_pilot" {
  type        = bool
  default     = false
  nullable    = false
  description = "Check Graph delivery with the original session loop and recovery cadence."
}

variable "worker_call_events_enabled" {
  type        = bool
  default     = false
  nullable    = false
  description = "Opt in to encrypted Graph call events after certificate and permission checks."
}

locals {
  # Only the pilot is scoped. Once wakeups are active any API may enqueue
  # work. Shared day/night servers and the two job services always participate.
  pilot_excluded_apis = toset([
    for name, api in var.api_services : name
    if var.worker_notification_pilot && !var.worker_notifications_enabled &&
    !contains(["curriculum_api", "coach_api", var.default_service], name) &&
    !anytrue([for path in api.paths : startswith("/curriculum_api/lecture-events/graph/", trimsuffix(path, "*"))])
  ])

  notification_subscriptions = var.worker_notification_pilot || var.worker_notifications_enabled
  notification_environment = local.notification_subscriptions ? tomap({
    LMS_GRAPH_RECONCILE         = tostring(var.worker_notifications_enabled)
    LMS_GRAPH_WAKEUPS           = tostring(var.worker_notifications_enabled)
    LMS_GRAPH_CALENDAR_EVENTS   = "true"
    LMS_GRAPH_CURRICULUM_EVENTS = tostring(var.worker_notifications_enabled)
    LMS_GRAPH_CALL_EVENTS       = tostring(var.worker_call_events_enabled)
  }) : tomap({})

  # The session worker has an explicit secret allowlist. APIs and coach jobs
  # already bind the JSON keys from app_secrets via app_secret_keys.
  call_secret_keys = var.worker_call_events_enabled ? [
    "LMS_GRAPH_CERTIFICATE_ID", "LMS_GRAPH_CERTIFICATES"
  ] : []

  call_configuration_valid = !var.worker_call_events_enabled || (
    local.notification_subscriptions && alltrue([
      for key in local.call_secret_keys : try(length(trimspace(var.app_secrets[key])) > 0, false)
    ])
  )

  session_command = var.worker_notifications_enabled ? [
    "python", "-u", "manage.py", "run_session_jobs", "--limit", "10"
  ] : ["sh", "-c", local.session_worker_command]
}
