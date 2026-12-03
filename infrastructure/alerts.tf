# ------------------------------------------------------------
# OPS-1: alarms that reach a person (improvement plan, M3 step 11).
#
# All alarms notify the existing SNS topic (monitoring.tf), which emails
# var.alert_email. Set it in infrastructure/alerts.auto.tfvars (git-ignored)
# and click the confirmation link AWS emails the first time.
#
# Per API target group:  5xx rate, p95 response time, unhealthy targets
# Load balancer:         its own 5xx (e.g. no healthy target at all)
# Per ECS service:       running tasks below desired for 10 minutes
#                        (also catches a night/day switch that didn't happen)
# ------------------------------------------------------------

locals {
  alert_actions = [aws_sns_topic.alerts.arn]

  # ECS service names as they appear in Container Insights
  alarm_ecs_services = merge(
    { for k, _ in local.api_services : k => replace(k, "_", "-") },
    { night_api = "night-api", day_api = "day-api", session_worker = "session-worker" },
  )
}

# More than 5% of a service's requests fail with 5xx for 5 minutes in a row
# (only counted when the service had at least 20 requests in that minute)
resource "aws_cloudwatch_metric_alarm" "api_5xx_rate" {
  for_each = local.api_services

  alarm_name          = "${local.name}-${replace(each.key, "_", "-")}-5xx-rate"
  alarm_description   = "More than 5% of ${replace(each.key, "_", "-")} requests return 5xx for 5 minutes. Check the service's logs and the last deploy."
  comparison_operator = "GreaterThanThreshold"
  threshold           = 5
  evaluation_periods  = 5
  datapoints_to_alarm = 5
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions

  metric_query {
    id          = "rate"
    expression  = "IF(requests >= 20, 100 * errors / requests, 0)"
    label       = "5xx %"
    return_data = true
  }
  metric_query {
    id = "errors"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      period      = 60
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api[each.key].arn_suffix
      }
    }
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
}

# p95 response time above the service's limit for 15 minutes in a row, only
# counted in 5-minute windows with at least 50 requests. (Tuned 2 Dec 2026:
# the first version, 8 of 10 one-minute points with no volume guard, sent
# ~170 emails in a day, mostly from quiet services where 2-3 slow requests
# make the p95.)
variable "p95_alarm_seconds" {
  description = "p95 limit per API service in seconds (default 2). learner_api is 5 until the training-plan dashboard fix (improvement plan M9 step 34) is live; then remove it"
  type        = map(number)
  default     = { learner_api = 5 }
}

resource "aws_cloudwatch_metric_alarm" "api_p95_latency" {
  for_each = local.api_services

  alarm_name          = "${local.name}-${replace(each.key, "_", "-")}-p95-latency"
  alarm_description   = "p95 response time of ${replace(each.key, "_", "-")} above ${lookup(var.p95_alarm_seconds, each.key, 2)} s for 15 minutes (5-minute windows with 50+ requests). Check the 'LMS/Slowest endpoints' saved query, CPU/memory and Neon."
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = lookup(var.p95_alarm_seconds, each.key, 2)
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions

  metric_query {
    id          = "busy_p95"
    expression  = "IF(requests >= 50, p95, 0)"
    label       = "p95 seconds (busy windows only)"
    return_data = true
  }
  metric_query {
    id = "p95"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "TargetResponseTime"
      period      = 300
      stat        = "p95"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api[each.key].arn_suffix
      }
    }
  }
  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      period      = 300
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api[each.key].arn_suffix
      }
    }
  }
}

# Any target failing its health check for 5 minutes
resource "aws_cloudwatch_metric_alarm" "api_unhealthy_hosts" {
  for_each = local.api_services

  alarm_name          = "${local.name}-${replace(each.key, "_", "-")}-unhealthy-hosts"
  alarm_description   = "At least one ${replace(each.key, "_", "-")} task fails the /health/ check for 5 minutes."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 5
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions
  dimensions = {
    LoadBalancer = aws_lb.main.arn_suffix
    TargetGroup  = aws_lb_target_group.api[each.key].arn_suffix
  }
}

# The load balancer itself returns 5xx (e.g. a service has no healthy task)
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "${local.name}-alb-5xx"
  alarm_description   = "The load balancer returned more than 10 of its own 5xx errors in 5 minutes. Usually a service with no healthy tasks."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_ELB_5XX_Count"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 10
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions
  dimensions = {
    LoadBalancer = aws_lb.main.arn_suffix
  }
}

# Fewer tasks running than the service wants, for 10 minutes in a row
resource "aws_cloudwatch_metric_alarm" "ecs_tasks_missing" {
  for_each = local.alarm_ecs_services

  alarm_name          = "${local.name}-${each.value}-tasks-missing"
  alarm_description   = "${each.value} has fewer running tasks than desired for 10 minutes. Check ECS service events (failed starts, image pull, health checks)."
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  evaluation_periods  = 10
  datapoints_to_alarm = 10
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions

  metric_query {
    id          = "missing"
    expression  = "desired - running"
    label       = "tasks missing"
    return_data = true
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
        ServiceName = each.value
      }
    }
  }
  metric_query {
    id = "running"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "RunningTaskCount"
      period      = 60
      stat        = "Minimum"
      dimensions = {
        ClusterName = aws_ecs_cluster.main.name
        ServiceName = each.value
      }
    }
  }
}

# A task's memory above memory_alarm_percent for 3 minutes in a row. Fargate
# kills a container that reaches its memory limit (in-flight requests fail and
# the service runs one task short until ECS replaces it). Maximum = the fullest
# task, not the service average. Added 3 Dec 2026 after day-api reached 95% of
# 8 GB during class hours.
resource "aws_cloudwatch_metric_alarm" "ecs_memory_high" {
  for_each = local.alarm_ecs_services

  alarm_name          = "${local.name}-${each.value}-memory-high"
  alarm_description   = "A ${each.value} task is above ${var.memory_alarm_percent}% of its memory for 3 minutes. At 100% Fargate kills it. Check the task's memory trend; raise the task memory or recycle workers."
  namespace           = "AWS/ECS"
  metric_name         = "MemoryUtilization"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  threshold           = var.memory_alarm_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching" # services at 0 tasks report nothing
  dimensions = {
    ClusterName = aws_ecs_cluster.main.name
    ServiceName = each.value
  }
  alarm_actions = local.alert_actions
  ok_actions    = local.alert_actions
}

variable "memory_alarm_percent" {
  description = "Memory % of a task (fullest task in the service) that raises the memory-high alarm"
  type        = number
  default     = 85
}
