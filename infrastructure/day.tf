# ------------------------------------------------------------
# Day mode: during class hours one shared service ("day-api") serves the
# paths of the shared APIs (var.night_mode_services, the same list night-api
# uses). Their own services stay at 0 tasks and only start when one API gets
# busy (on_demand.tf), then stop again once it is quiet.
#
# Same trick as night mode: day-api is registered in the shared APIs' target
# groups, so the load balancer rules never change. When an API's own service
# starts, its tasks join the same target group and take part of the load.
#
# Schedule (var.daytime_timezone, Monday-Friday; weekends are night mode):
#   07:30  day-api starts (day_min_tasks)       - with night-api for 30 min
#   08:00  night-api -> 0
#   08:30  day-api minimum -> day_class_min_tasks (class hours)
#   18:00  day-api minimum -> day_min_tasks
#   19:45  night-api starts                     - with day-api for 15 min
#   20:00  day-api -> 0
# day-api is sized for a NORMAL day, not the peak: auto scaling adds tasks
# (CPU target, burst rule, fast 10-second load metric) only up to
# day_max_tasks. When it is nearly full and busy, the dedicated service of
# each API that is above its normal traffic starts and takes over its share
# (on_demand.tf), so only the busy API scales, on its own task size.
# var.day_api_enabled = false turns it off.
# ------------------------------------------------------------

locals {
  day_enabled = var.day_api_enabled && local.night_enabled
}

resource "aws_ecs_task_definition" "day" {
  count = local.day_enabled ? 1 : 0

  # Keep the serving revision available until its replacement is registered.
  skip_destroy = var.retain_service_revisions

  lifecycle {
    create_before_destroy = true
  }

  family                   = "${local.name}-day-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.day_size.cpu
  memory                   = var.day_size.memory
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode(concat([{
    name      = "app"
    image     = local.app_image
    essential = true

    portMappings = [{ containerPort = local.night_port, protocol = "tcp" }]

    environment = [
      for k, v in merge(local.app_environment, local.request_limit_environment, local.web_switches, lookup(local.otel_app_environment, "day-api", {}), local.messaging_environment, {
        PORT                = tostring(local.night_port)
        WEB_CONCURRENCY     = tostring(var.day_size.workers)
        LOAD_METRIC_SERVICE = "day-api"
      }) :
      { name = k, value = v }
    ]

    # Serves login paths, so it needs the same extra secrets as login-api
    secrets = concat([
      for k in local.app_secret_keys :
      { name = k, valueFrom = "${aws_secretsmanager_secret.app.arn}:${k}::" }
    ], local.shared_notification_secrets, local.evidrise_export_secrets, local.messaging_secrets) # evidrise_export.tf, messaging.tf

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "day-api"
      }
    }

    stopTimeout = 60
  }], lookup(local.otel_sidecars, "day-api", []))) # tracing.tf
}

resource "aws_ecs_service" "day" {
  count = local.day_enabled ? 1 : 0

  name            = "day-api"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.day[0].arn
  desired_count   = 0 # the schedule below starts it in the morning

  capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }

  network_configuration {
    subnets          = aws_subnet.app[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  # One registration per shared API's target group (max 5 per ECS service)
  dynamic "load_balancer" {
    for_each = toset(local.night_services)
    content {
      target_group_arn = aws_lb_target_group.api[load_balancer.value].arn
      container_name   = "app"
      container_port   = local.night_port
    }
  }

  health_check_grace_period_seconds  = 60
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  availability_zone_rebalancing      = "ENABLED"
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  propagate_tags = "SERVICE"

  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [aws_lb_listener.http, aws_lb_listener_rule.api, aws_secretsmanager_secret_version.app, aws_iam_role_policy.messaging_read_secret, aws_ecs_cluster_capacity_providers.main]
}

resource "aws_appautoscaling_target" "day" {
  count = local.day_enabled ? 1 : 0

  service_namespace  = "ecs"
  scalable_dimension = "ecs:service:DesiredCount"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.day[0].name}"
  min_capacity       = 0
  max_capacity       = 0 # the schedule opens it (07:30) and closes it (20:00)

  lifecycle {
    # Scheduled actions own min/max capacity (day/night switch)
    ignore_changes = [min_capacity, max_capacity]
  }
}

resource "aws_appautoscaling_policy" "day_cpu" {
  count = local.day_enabled ? 1 : 0

  name               = "${local.name}-day-api-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.day[0].service_namespace
  scalable_dimension = aws_appautoscaling_target.day[0].scalable_dimension
  resource_id        = aws_appautoscaling_target.day[0].resource_id

  target_tracking_scaling_policy_configuration {
    target_value = var.cpu_target
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    scale_out_cooldown = 60
    scale_in_cooldown  = 300
  }
}

# Burst: add day_burst_step tasks at once, from the 1-minute CPU or the app's
# 10-second load metric (whichever fires first). Smaller than the services'
# burst_step so one burst doesn't fill day-api to its max at once.
resource "aws_appautoscaling_policy" "day_burst" {
  count = local.day_enabled && var.burst_scale_out ? 1 : 0

  name               = "${local.name}-day-api-burst"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.day[0].service_namespace
  scalable_dimension = aws_appautoscaling_target.day[0].scalable_dimension
  resource_id        = aws_appautoscaling_target.day[0].resource_id

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 60
    metric_aggregation_type = "Average"
    step_adjustment {
      metric_interval_lower_bound = 0
      scaling_adjustment          = var.day_burst_step
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "day_burst" {
  count = local.day_enabled && var.burst_scale_out ? 1 : 0

  # CPU counts only while requests are in progress (as night-api, night.tf).
  # On 7 Dec 2026 day-api went 2 -> 6 tasks four times at 61-72% CPU with
  # only 0.05-0.22 requests per worker: background work and the new tasks'
  # own start-up CPU, so the added tasks sat idle. The real spike of 4 Dec
  # (99% CPU) had 0.29-0.41 requests per worker and still fires.
  alarm_name          = "${local.name}-day-api-cpu-burst"
  alarm_description   = "CPU above ${var.burst_cpu_threshold}% with over ${var.day_burst_min_concurrency} requests in progress per worker, for 2 minutes: add ${var.day_burst_step} tasks. CPU without requests (start-up, background work) does not count."
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  threshold           = var.burst_cpu_threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "busy"
    expression  = "IF(FILL(conc, 0) > ${var.day_burst_min_concurrency}, cpu, 0)"
    label       = "day-api CPU while requests are in progress"
    return_data = true
  }

  metric_query {
    id = "cpu"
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

  metric_query {
    id = "conc"
    metric {
      namespace   = "LMS/App"
      metric_name = "ConcurrentRequests"
      period      = 60
      stat        = "Average"
      dimensions = {
        Service = "day-api"
      }
    }
  }

  alarm_actions = [aws_appautoscaling_policy.day_burst[0].arn]
}

variable "day_burst_min_concurrency" {
  description = "Requests in progress per worker (LMS/App ConcurrentRequests) above which day-api's CPU burst rule may fire. Real load on 4 Dec 2026 reached 0.29-0.41; false bursts on 7 Dec stayed at or below 0.22."
  type        = number
  default     = 0.25
}

resource "aws_cloudwatch_metric_alarm" "day_fast" {
  count = local.day_enabled && var.burst_scale_out && var.fast_scale_out ? 1 : 0

  alarm_name          = "${local.name}-day-api-load-fast"
  alarm_description   = "Over ${var.fast_concurrency_threshold} requests in progress per worker for 20 s: add ${var.day_burst_step} tasks"
  namespace           = "LMS/App"
  metric_name         = "ConcurrentRequests"
  statistic           = "Average"
  period              = 10
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = var.fast_concurrency_threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions = {
    Service = "day-api"
  }
  alarm_actions = [aws_appautoscaling_policy.day_burst[0].arn]
}

# ---- the schedule ----

resource "aws_appautoscaling_scheduled_action" "day_api_start" {
  count = local.day_enabled ? 1 : 0

  name               = "${local.name}-day-api-start"
  service_namespace  = aws_appautoscaling_target.day[0].service_namespace
  scalable_dimension = aws_appautoscaling_target.day[0].scalable_dimension
  resource_id        = aws_appautoscaling_target.day[0].resource_id
  schedule           = var.day_api_start
  timezone           = var.daytime_timezone

  scalable_target_action {
    min_capacity = var.day_min_tasks
    max_capacity = var.day_max_tasks
  }
}

resource "aws_appautoscaling_scheduled_action" "day_api_class_start" {
  count = local.day_enabled ? 1 : 0

  name               = "${local.name}-day-api-class-start"
  service_namespace  = aws_appautoscaling_target.day[0].service_namespace
  scalable_dimension = aws_appautoscaling_target.day[0].scalable_dimension
  resource_id        = aws_appautoscaling_target.day[0].resource_id
  schedule           = var.day_api_class_start
  timezone           = var.daytime_timezone

  scalable_target_action {
    min_capacity = var.day_class_min_tasks
    max_capacity = var.day_max_tasks
  }

  depends_on = [aws_appautoscaling_scheduled_action.day_api_start]
}

resource "aws_appautoscaling_scheduled_action" "day_api_class_end" {
  count = local.day_enabled ? 1 : 0

  name               = "${local.name}-day-api-class-end"
  service_namespace  = aws_appautoscaling_target.day[0].service_namespace
  scalable_dimension = aws_appautoscaling_target.day[0].scalable_dimension
  resource_id        = aws_appautoscaling_target.day[0].resource_id
  schedule           = var.daytime_end
  timezone           = var.daytime_timezone

  scalable_target_action {
    min_capacity = var.day_min_tasks
    max_capacity = var.day_max_tasks
  }

  depends_on = [aws_appautoscaling_scheduled_action.day_api_class_start]
}

resource "aws_appautoscaling_scheduled_action" "day_api_stop" {
  count = local.day_enabled ? 1 : 0

  name               = "${local.name}-day-api-stop"
  service_namespace  = aws_appautoscaling_target.day[0].service_namespace
  scalable_dimension = aws_appautoscaling_target.day[0].scalable_dimension
  resource_id        = aws_appautoscaling_target.day[0].resource_id
  schedule           = var.night_big_stop # 20:00, when night-api has taken over
  timezone           = var.daytime_timezone

  scalable_target_action {
    min_capacity = 0
    max_capacity = 0
  }

  # Never before night-api has its start action
  depends_on = [aws_appautoscaling_scheduled_action.night_api_start]
}

# ---- settings ----

variable "day_api_enabled" {
  description = "Run the shared day-api in class hours and keep the shared APIs' own services at 0 until they get busy (on_demand.tf). false = the old per-service daytime minimums"
  type        = bool
  default     = true
}

variable "day_size" {
  description = "day-api task size. 2 vCPU: sign-in (password hashing) is CPU bound (1 vCPU made login p50 0.04s -> 3.9s, 2 Dec 2026). 10 GB: memory grows through the day (8 workers); on 8 GB a task reached 94% by 14:10 on 3 Dec 2026, so 8 GB is too tight"
  type = object({
    cpu     = number
    memory  = number
    workers = number
  })
  default = { cpu = 2048, memory = 10240, workers = 8 }
}

variable "day_min_tasks" {
  description = "day-api tasks outside class hours (07:30-08:30, 18:00-20:00); 2 = one can fail or be replaced without an outage (~90 learners at ~45 per task)"
  type        = number
  default     = 2
}

variable "day_class_min_tasks" {
  description = "day-api tasks during class hours (day_api_class_start until daytime_end); ~90 learners at ~45 per task. A normal class day used 0.4 vCPU median, 3.9 vCPU at the busiest minute (3 Dec 2026); auto scaling and the dedicated services cover the rest"
  type        = number
  default     = 2
}

variable "day_max_tasks" {
  description = "Most day-api tasks auto scaling may add (6 x 2 vCPU = 12 vCPU, ~270 learners). Kept small on purpose: day-api covers a normal day; beyond that the busy APIs' own services take over (on_demand.tf)"
  type        = number
  default     = 6
}

variable "day_burst_step" {
  description = "Tasks day-api's burst rule adds at once (CPU above burst_cpu_threshold or the fast load metric); smaller than burst_step so one burst doesn't fill day_max_tasks"
  type        = number
  default     = 2
}

variable "day_api_start" {
  description = "When day-api starts (in daytime_timezone); 30 min before night-api stops so it is healthy first"
  type        = string
  default     = "cron(30 7 ? * MON-FRI *)"
}

variable "day_api_class_start" {
  description = "When day-api goes up to day_class_min_tasks, ahead of the 09:00 class start"
  type        = string
  default     = "cron(30 8 ? * MON-FRI *)"
}

# ---- day-api full ----
# day-api at its max for 10 minutes means the dedicated services aren't
# taking over (their API is below its pressure threshold, or they can't start)
resource "aws_cloudwatch_metric_alarm" "day_full" {
  count = local.day_enabled ? 1 : 0

  alarm_name          = "${local.name}-day-api-full"
  alarm_description   = "day-api has been at its max (${var.day_max_tasks} tasks) for 10 minutes. Check which API is busy and whether its own service started (on-demand pressure start alarms)."
  namespace           = "ECS/ContainerInsights"
  metric_name         = "RunningTaskCount"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 10
  datapoints_to_alarm = 10
  threshold           = var.day_max_tasks
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  dimensions = {
    ClusterName = aws_ecs_cluster.main.name
    ServiceName = aws_ecs_service.day[0].name
  }
  alarm_actions = local.alert_actions
  ok_actions    = local.alert_actions
}
