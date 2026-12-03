# ------------------------------------------------------------
# On-demand services: while day-api (day.tf) serves the shared APIs, their
# own services sit at 0 tasks. When one API gets busy, its own service
# starts; when that API has been quiet for a while, it stops again.
#
#   start: either, for 2 minutes in a row while the service has no tasks
#          - traffic: the API's target group gets more than <start>
#            requests a minute, or
#          - pressure: day-api is nearly full (on_demand_pressure_day_tasks
#            or more tasks) with CPU above burst_cpu_threshold, and this API
#            gets more than <pressure> requests a minute (above its normal
#            level). Only the APIs causing the load start, not all of them.
#          -> on_demand_start_tasks tasks (they join the same target group,
#          so the load balancer splits that API's traffic with day-api).
#          Once running, the service's normal CPU, burst, fast-load and
#          headroom rules (autoscaling.tf) add more tasks if needed.
#   stop:  fewer than <stop> requests a minute for on_demand_quiet_minutes
#          minutes in a row AND day-api below on_demand_stop_day_tasks tasks
#          -> 0 tasks (open requests drain first). The day-api check stops a
#          service handing its load back to a day-api that is still busy.
#
# <stop> is lower than <start> and needs a long quiet spell, so a service
# doesn't start and stop over and over when the load hovers near the line.
# Request counts are the API's total (day-api + its own tasks), so they
# measure demand, not how busy each task is.
# At night the night stop action holds these services at max 0, so nothing
# starts; night-api scales itself instead.
# ------------------------------------------------------------

locals {
  # Shared APIs that day-api serves: their own services stay at 0 all day
  day_shared_services = local.day_enabled ? local.night_services : []

  # day-api this full (and busy) counts as pressure
  on_demand_pressure_day_tasks = coalesce(var.on_demand_pressure_day_tasks, var.day_max_tasks - 1)

  on_demand_services = {
    for k in local.day_shared_services : k => var.on_demand_thresholds[k]
    if contains(keys(var.on_demand_thresholds), k)
  }
}

resource "aws_appautoscaling_policy" "on_demand_start" {
  for_each = local.on_demand_services

  name               = "${local.name}-${replace(each.key, "_", "-")}-on-demand-start"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.api[each.key].service_namespace
  scalable_dimension = aws_appautoscaling_target.api[each.key].scalable_dimension
  resource_id        = aws_appautoscaling_target.api[each.key].resource_id

  step_scaling_policy_configuration {
    adjustment_type         = "ExactCapacity"
    cooldown                = 60
    metric_aggregation_type = "Maximum"
    step_adjustment {
      metric_interval_lower_bound = 0
      scaling_adjustment          = var.on_demand_start_tasks
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "on_demand_start" {
  for_each = local.on_demand_services

  alarm_name          = "${local.name}-${replace(each.key, "_", "-")}-on-demand-start"
  alarm_description   = "${replace(each.key, "_", "-")} above ${each.value.start} requests/min for 2 minutes while its own service is stopped: start ${var.on_demand_start_tasks} tasks"
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.start
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  treat_missing_data  = "notBreaching"

  # Requests a minute, counted only while the service has no tasks, so this
  # never cuts back a service that is already running and has grown
  metric_query {
    id          = "start"
    expression  = "IF(FILL(desired, 0) < 1, FILL(requests, 0), 0)"
    label       = "requests/min while stopped"
    return_data = true
  }
  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      period      = 60
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api[each.key].arn_suffix
      }
    }
  }
  metric_query {
    id = "desired"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "DesiredTaskCount"
      period      = 60
      stat        = "Maximum"
      dimensions = {
        ClusterName = aws_ecs_cluster.main.name
        ServiceName = aws_ecs_service.api[each.key].name
      }
    }
  }

  alarm_actions = [aws_appautoscaling_policy.on_demand_start[each.key].arn]
}

# Pressure start: day-api is nearly full and busy, and this API is above its
# normal traffic -> start its own service (same start policy as above)
resource "aws_cloudwatch_metric_alarm" "on_demand_pressure_start" {
  for_each = local.on_demand_services

  alarm_name          = "${local.name}-${replace(each.key, "_", "-")}-on-demand-pressure-start"
  alarm_description   = "day-api at ${local.on_demand_pressure_day_tasks}+ tasks with CPU above ${var.burst_cpu_threshold}% and ${replace(each.key, "_", "-")} above ${each.value.pressure} requests/min for 2 minutes while its own service is stopped: start ${var.on_demand_start_tasks} tasks"
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.pressure
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "start"
    expression  = "IF(FILL(desired, 0) < 1 AND FILL(day, 0) >= ${local.on_demand_pressure_day_tasks} AND FILL(daycpu, 0) > ${var.burst_cpu_threshold}, FILL(requests, 0), 0)"
    label       = "requests/min while day-api is nearly full and this service is stopped"
    return_data = true
  }
  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      period      = 60
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api[each.key].arn_suffix
      }
    }
  }
  metric_query {
    id = "desired"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "DesiredTaskCount"
      period      = 60
      stat        = "Maximum"
      dimensions = {
        ClusterName = aws_ecs_cluster.main.name
        ServiceName = aws_ecs_service.api[each.key].name
      }
    }
  }
  metric_query {
    id = "day"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "RunningTaskCount"
      period      = 60
      stat        = "Maximum"
      dimensions = {
        ClusterName = aws_ecs_cluster.main.name
        ServiceName = aws_ecs_service.day[0].name
      }
    }
  }
  metric_query {
    id = "daycpu"
    metric {
      namespace   = "AWS/ECS"
      metric_name = "CPUUtilization"
      period      = 60
      stat        = "Average"
      dimensions = {
        ClusterName = aws_ecs_cluster.main.name
        ServiceName = aws_ecs_service.day[0].name
      }
    }
  }

  alarm_actions = [aws_appautoscaling_policy.on_demand_start[each.key].arn]
}

resource "aws_appautoscaling_policy" "on_demand_stop" {
  for_each = local.on_demand_services

  name               = "${local.name}-${replace(each.key, "_", "-")}-on-demand-stop"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.api[each.key].service_namespace
  scalable_dimension = aws_appautoscaling_target.api[each.key].scalable_dimension
  resource_id        = aws_appautoscaling_target.api[each.key].resource_id

  step_scaling_policy_configuration {
    adjustment_type         = "ExactCapacity"
    cooldown                = 60
    metric_aggregation_type = "Maximum"
    step_adjustment {
      metric_interval_upper_bound = 0
      scaling_adjustment          = 0
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "on_demand_stop" {
  for_each = local.on_demand_services

  alarm_name          = "${local.name}-${replace(each.key, "_", "-")}-on-demand-stop"
  alarm_description   = "${replace(each.key, "_", "-")} below ${each.value.stop} requests/min for ${var.on_demand_quiet_minutes} minutes while day-api has fewer than ${var.on_demand_stop_day_tasks} tasks: stop its own service (day-api keeps serving it)"
  comparison_operator = "LessThanThreshold"
  threshold           = each.value.stop
  evaluation_periods  = var.on_demand_quiet_minutes
  datapoints_to_alarm = var.on_demand_quiet_minutes
  treat_missing_data  = "breaching" # no requests at all = quiet

  # While day-api still has on_demand_stop_day_tasks or more tasks it is
  # busy, so report the stop threshold itself (= not quiet)
  metric_query {
    id          = "quiet"
    expression  = "IF(FILL(day, 0) < ${var.on_demand_stop_day_tasks}, FILL(requests, 0), ${each.value.stop})"
    label       = "requests/min (only while day-api is not busy)"
    return_data = true
  }
  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      period      = 60
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api[each.key].arn_suffix
      }
    }
  }
  metric_query {
    id = "day"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "RunningTaskCount"
      period      = 60
      stat        = "Maximum"
      dimensions = {
        ClusterName = aws_ecs_cluster.main.name
        ServiceName = aws_ecs_service.day[0].name
      }
    }
  }

  alarm_actions = [aws_appautoscaling_policy.on_demand_stop[each.key].arn]
}

# ---- settings ----

variable "on_demand_thresholds" {
  description = "Requests per minute (whole API) at which a shared API's own service starts, and below which it stops after on_demand_quiet_minutes. From weekday 08:00-18:00 traffic, 18 Nov - 2 Dec 2026: start ~ the busiest 1% of minutes, stop ~ the busiest 5%. pressure = just above the API's normal level: it starts at this rate when day-api is nearly full and busy"
  type = map(object({
    start    = number
    stop     = number
    pressure = number
  }))
  default = {
    learner_api    = { start = 300, stop = 200, pressure = 150 } # normal 123/min, busiest 1% 272
    curriculum_api = { start = 100, stop = 60, pressure = 40 }   # normal 16, busiest 1% 88
    login_api      = { start = 30, stop = 15, pressure = 10 }    # normal 3, busiest 1% 23
    coach_api      = { start = 30, stop = 12, pressure = 5 }     # normal 1, busiest 1% 20
    engagement_api = { start = 30, stop = 12, pressure = 5 }     # normal 1, busiest 1% 23
  }
  validation {
    condition     = alltrue([for v in values(var.on_demand_thresholds) : v.stop < v.start && v.pressure < v.start])
    error_message = "stop must be lower than start, or a service could start and stop over and over; pressure must be lower than start."
  }
}

variable "on_demand_pressure_day_tasks" {
  description = "day-api tasks (with CPU above burst_cpu_threshold) that count as pressure and start the busy APIs' own services; null = day_max_tasks - 1"
  type        = number
  default     = null
}

variable "on_demand_stop_day_tasks" {
  description = "A shared API's own service only stops (when quiet) while day-api has fewer tasks than this, so it never hands its load back to a busy day-api"
  type        = number
  default     = 4
}

variable "on_demand_start_tasks" {
  description = "Tasks a shared API's own service starts with when it gets busy (its auto scaling adds more)"
  type        = number
  default     = 2
}

variable "on_demand_quiet_minutes" {
  description = "Minutes in a row below the stop threshold before a shared API's own service stops"
  type        = number
  default     = 20
}
