# Pilot one existing singleton at a time. No resources or flags by default.
# Bind only dedicated worker roles here. Web publishers can request a wake,
# never a drain. Keep the services' normal Terraform desired_count = 1 so
# an ordinary rollout starts warm even if the previous task was parked.
variable "worker_parking_enabled" {
  type        = bool
  default     = false
  nullable    = false
  description = "Allow selected workers to park only after validating warm wake and watchdog delivery."
}

variable "worker_capacity_roles" {
  description = "Map coach or session to the dedicated ECS task role name. Requires a successful warm signal pilot."
  type        = map(string)
  default     = {}
  nullable    = false
  validation {
    condition = alltrue([for k, v in var.worker_capacity_roles :
      contains(["session", "coach"], k) && can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", v))
    ]) && length(distinct(values(var.worker_capacity_roles))) == length(var.worker_capacity_roles)
    error_message = "Use a distinct dedicated worker role for each selected service."
  }
}

locals {
  capacity_services = { for k, role in var.worker_capacity_roles : k => k == "coach" ? "coach-jobs" : "session-worker" }
  capacity_arns = { for k, name in local.capacity_services :
    k => "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:service/${aws_ecs_cluster.main.name}/${name}"
  }
  capacity_controllers = { for pair in setproduct(keys(local.capacity_services), ["wake", "park"]) :
    "${pair[0]}-${pair[1]}" => { service = pair[0], mode = pair[1] }
  }
  capacity_environment = { for key, cfg in local.capacity_controllers :
    "LMS_${upper(cfg.service)}_${upper(cfg.mode)}_ARN" => aws_sfn_state_machine.capacity[key].arn
    if cfg.mode == "wake" || var.worker_parking_enabled
  }
  # Only known task identities may receive StartExecution. A dedicated
  # coach still needs wake access when only the session worker can park.
  worker_role_names = {
    session = "${local.name}-tutor-video-dispatch"
    coach   = "${local.name}-coach-worker"
  }
  capacity_publishers = length(local.capacity_services) == 0 ? {} : merge(
    { web = aws_iam_role.task.name },
    contains(keys(local.capacity_services), "session") ? { session = local.worker_role_names.session } : {},
    var.coach_dedicated_role_enabled ? { coach = aws_iam_role.coach_worker[0].name } : {}
  )
}

resource "aws_iam_role" "capacity" {
  for_each = local.capacity_services
  name     = "${local.name}-idle-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow", Action = "sts:AssumeRole"
      Principal = { Service = "states.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:states:${var.aws_region}:${data.aws_caller_identity.current.account_id}:stateMachine:${local.name}-${each.key}-*" }
      }
    }]
  })
  lifecycle {
    precondition {
      condition = (
        var.worker_notifications_enabled && !var.worker_notification_pilot && var.idle_efficiency.coalesce_worker_reads &&
        (each.key == "session" ? var.session_worker_enabled : var.coach_dedicated_role_enabled) &&
        var.worker_capacity_roles[each.key] == local.worker_role_names[each.key] &&
        !contains([aws_iam_role.task.name, aws_iam_role.task_execution.name], var.worker_capacity_roles[each.key])
      )
      error_message = "A dedicated task role, active signal scheduler and shared idle reads are mandatory before enabling parking."
    }
  }
}

resource "aws_iam_role_policy" "capacity" {
  for_each = local.capacity_services
  name     = "control-single-service"
  role     = aws_iam_role.capacity[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["ecs:UpdateService", "ecs:DescribeServices"], Resource = local.capacity_arns[each.key] },
      { Effect = "Allow", Action = "ecs:ListTasks", Resource = "*", Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn } } }
    ]
  })
}

resource "aws_sfn_state_machine" "capacity" {
  for_each = local.capacity_controllers
  name     = "${local.name}-${each.key}"
  role_arn = aws_iam_role.capacity[each.value.service].arn
  type     = "STANDARD"
  definition = templatefile("${path.module}/worker_${each.value.mode}.asl.json.tftpl", {
    cluster = aws_ecs_cluster.main.arn
    service = local.capacity_services[each.value.service]
  })
  depends_on = [aws_iam_role_policy.capacity]
}

resource "aws_iam_role_policy" "capacity_sender" {
  for_each = local.capacity_publishers
  name     = "${local.name}-wake-${each.key}"
  role     = each.value
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = "states:StartExecution"
      Resource = [for key, cfg in local.capacity_controllers : aws_sfn_state_machine.capacity[key].arn
      if cfg.mode == "wake" || (cfg.service == each.key && var.worker_parking_enabled)]
    }]
  })
}

# Independent recovery still works if no web task or Valkey subscriber is alive.
resource "aws_iam_role" "capacity_watchdog" {
  count = length(local.capacity_services) > 0 ? 1 : 0
  name  = "${local.name}-wake-watchdog"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow", Action = "sts:AssumeRole"
      Principal = { Service = "scheduler.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnEquals    = { "aws:SourceArn" = "arn:aws:scheduler:${var.aws_region}:${data.aws_caller_identity.current.account_id}:schedule-group/default" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "capacity_watchdog" {
  count = length(local.capacity_services) > 0 ? 1 : 0
  name  = "restore-singletons"
  role  = aws_iam_role.capacity_watchdog[0].name
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "states:StartExecution", Resource = [for k in keys(local.capacity_services) : aws_sfn_state_machine.capacity["${k}-wake"].arn] }]
  })
}

resource "aws_scheduler_schedule" "capacity_watchdog" {
  for_each            = local.capacity_services
  name                = "${local.name}-restore-${each.key}"
  schedule_expression = "cron(0/15 * * * ? *)"
  flexible_time_window { mode = "OFF" }
  target {
    arn      = aws_sfn_state_machine.capacity["${each.key}-wake"].arn
    role_arn = aws_iam_role.capacity_watchdog[0].arn
    input    = jsonencode({ scheduled = true })
    retry_policy {
      maximum_event_age_in_seconds = 180
      maximum_retry_attempts       = 2
    }
  }
  depends_on = [aws_iam_role_policy.capacity_watchdog]
}
