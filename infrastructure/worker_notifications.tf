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

# Pin a dedicated, labelled version of the existing app secret per integration.
# Only version IDs enter Terraform. Do not change the shared AWSCURRENT label.
variable "notification_secret_versions" {
  type        = map(string)
  default     = {}
  nullable    = false
  description = "Optional Secrets Manager version IDs keyed by graph or quality. Never supply secret values."

  validation {
    condition = alltrue([
      for k, id in var.notification_secret_versions :
      contains(["graph", "quality"], k) && can(regex("^[A-Za-z0-9-]{32,64}$", id))
    ])
    error_message = "Use graph or quality with a 32-64 character version ID."
  }
}

locals {
  # Match the first enabled ALB rule in service-name priority order. Quote
  # literal path characters. Only '*' and '?' are wildcards in path patterns.
  notification_receivers = {
    for kind, route in {
      graph   = "/curriculum_api/lecture-events/graph/"
      quality = "/engagement_api/quality-ticket-events/"
      } : kind => try([
        for name, api in local.api_services : name if anytrue([
          for path in api.paths : can(regex(format("^%s$", join("", [
            for ch in regexall(".", path) : ch == "*" ? ".*" : ch == "?" ? "." : "\\Q${ch}\\E"
          ])), route))
        ])
    ][0], var.default_service)
  }

  # Only the pilot is scoped. Once wakeups are active any API may enqueue
  # work. Shared day/night servers and the two job services always participate.
  pilot_excluded_apis = toset([
    for name, api in var.api_services : name
    if var.worker_notification_pilot && !var.worker_notifications_enabled &&
    !contains(["curriculum_api", "coach_api", var.default_service, local.notification_receivers.graph], name) &&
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

  # Keep these keys out of the common ECS environment even if they exist
  # in the legacy shared secret. The pilot never consumes ticket events.
  graph_keys        = ["LMS_GRAPH_CERTIFICATE_ID", "LMS_GRAPH_CERTIFICATES"]
  quality_key       = "LMS_QUALITY_WEBHOOK_SECRET"
  notification_keys = concat(local.graph_keys, [local.quality_key])
  call_secret_keys  = var.worker_call_events_enabled ? local.graph_keys : []
  graph_version     = lookup(var.notification_secret_versions, "graph", "")
  quality_version   = lookup(var.notification_secret_versions, "quality", "")
  quality_secret_enabled = var.worker_notifications_enabled && (
    local.quality_version != "" || contains(nonsensitive(keys(var.app_secrets)), local.quality_key)
  )
  call_configuration_valid = !var.worker_call_events_enabled || (
    local.notification_subscriptions && (local.graph_version != "" || alltrue([
      for key in local.call_secret_keys : try(length(trimspace(var.app_secrets[key])) > 0, false)
    ]))
  )

  graph_secrets = [
    for k in local.call_secret_keys :
    { name = k, valueFrom = "${local.notification_secret_arn}:${k}::${local.graph_version}" }
  ]
  quality_secrets = local.quality_secret_enabled ? [{
    name      = local.quality_key
    valueFrom = "${local.notification_secret_arn}:${local.quality_key}::${local.quality_version}"
  }] : []
  # Shared day and night tasks serve both callbacks.
  shared_notification_secrets = concat(local.graph_secrets, local.quality_secrets)
  api_notification_secrets = {
    for name in keys(local.api_services) : name => concat(
      name == local.notification_receivers.graph ? local.graph_secrets : [],
      name == local.notification_receivers.quality ? local.quality_secrets : []
    )
  }

  session_command = var.worker_notifications_enabled ? [
    "python", "-u", "manage.py", "run_session_jobs", "--limit", "10"
  ] : ["sh", "-c", local.session_worker_command]
}
