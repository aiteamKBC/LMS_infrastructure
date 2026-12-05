# ------------------------------------------------------------
# OPS-4: one place to see the LMS's health (improvement plan, M6 step 21).
#
#   Dashboard "lms-staging-overview"  requests, errors, latency, tasks,
#                                     CPU/memory, Valkey, NAT, vCPU quota,
#                                     alarm states, slowest pages
#   Saved queries "LMS/..."           Logs Insights > Saved queries
#
# M9 step 36 (OPS-8, PERF-5) adds a KPI section under the alarms and a
# database section at the bottom. Needs kpi.tf (sign-in metrics, monthly
# cost figures). The Neon graphs fill once M8's Neon monitor runs.
#
# Needs M3 (the alarm widget lists M3's alarms). Costs ~$3/month
# (the first 3 dashboards are free; queries bill per GB scanned when run).
# Log widgets re-run their query on every load or refresh: about $0.08 for
# a 1-week range, so don't leave auto-refresh on with long ranges.
# ------------------------------------------------------------

locals {
  dash_lb       = aws_lb.main.arn_suffix
  dash_services = merge({ for k, _ in local.api_services : k => replace(k, "_", "-") }, { night_api = "night-api", day_api = "day-api", session_worker = "session-worker" })
  dash_valkey   = sort(tolist(aws_elasticache_replication_group.valkey.member_clusters))
  dash_logs     = aws_cloudwatch_log_group.api.name

  dash_alarms = concat(
    [aws_cloudwatch_metric_alarm.alb_5xx.arn],
    [for a in aws_cloudwatch_metric_alarm.api_5xx_rate : a.arn],
    [for a in aws_cloudwatch_metric_alarm.api_p95_latency : a.arn],
    [for a in aws_cloudwatch_metric_alarm.api_unhealthy_hosts : a.arn],
    [for a in aws_cloudwatch_metric_alarm.ecs_tasks_missing : a.arn],
  )

  tg_metric = { for k, _ in local.api_services : k => ["TargetGroup", aws_lb_target_group.api[k].arn_suffix, "LoadBalancer", local.dash_lb] }

  # Sign-in metrics from kpi.tf
  dash_signin = { for k, m in local.kpi_log_metrics : k => [local.kpi_namespace, aws_cloudwatch_log_metric_filter.kpi[k].metric_transformation[0].name] }

  dash_widgets = [
    { type = "text", x = 0, y = 0, width = 24, height = 2, properties = {
    markdown = "## KBC LMS - health overview\nWeekly review (Monday, time range 1 week): KPIs first (improvement-plan/m9/KPIS.md), then walk the page top to bottom (improvement-plan/m6/WEEKLY_REVIEW.md). Red alarms first, then errors, latency, capacity, cost drivers, database." } },
    { type = "alarm", x = 0, y = 2, width = 24, height = 4, properties = {
    title = "Alarms (M3)", alarms = local.dash_alarms, sortBy = "stateUpdatedTimestamp", states = ["ALARM", "INSUFFICIENT_DATA", "OK"] } },

    # ---- KPIs (M9 step 36, OPS-8): numbers cover the whole time range picked ----
    { type = "text", x = 0, y = 6, width = 24, height = 2, properties = {
    markdown = "### KPIs and targets\n**p95** under 2 s for every service (alarm level), goal under 1 s · **5xx** under 0.1% · **availability** 99.5% or more in term (C1) · **password sign-ins OK** above 90% · **active learners**: compare with the same weekday last week · **cost per active learner**: lower every month · **weekly-plan database stage** p95 under 500 ms (step 34). Tiles cover the whole time range you pick." } },
    { type = "metric", x = 0, y = 8, width = 7, height = 5, properties = {
      title = "p95 response time, s (whole range)", region = var.aws_region, view = "singleValue", setPeriodToTimeRange = true, stat = "p95", period = 300,
    metrics = [for k, d in local.tg_metric : concat(["AWS/ApplicationELB", "TargetResponseTime"], d, [{ label = replace(k, "_", "-") }])] } },
    { type = "metric", x = 7, y = 8, width = 7, height = 5, properties = {
      title = "5xx rate and availability, % (whole range)", region = var.aws_region, view = "singleValue", setPeriodToTimeRange = true, stat = "Sum", period = 300,
      metrics = concat(
        [for k, d in local.tg_metric : concat(["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count"], d, [{ id = "e_${k}", visible = false }])],
        [for k, d in local.tg_metric : concat(["AWS/ApplicationELB", "RequestCount"], d, [{ id = "r_${k}", visible = false }])],
        [for k, _ in local.tg_metric : [{ expression = "100 * FILL(e_${k}, 0) / r_${k}", id = "x_${k}", label = replace(k, "_", "-") }]],
        [
          ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", local.dash_lb, { id = "e_all", visible = false }],
          ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", local.dash_lb, { id = "r_all", visible = false }],
          [{ expression = "100 * FILL(e_all, 0) / r_all", id = "x_all", label = "all services" }],
          # Availability (C1 target 99.5% in term): requests answered without
          # a 5xx from the app or from the load balancer itself (no healthy task)
          ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", local.dash_lb, { id = "l_all", visible = false }],
          [{ expression = "100 - 100 * (FILL(e_all, 0) + FILL(l_all, 0)) / r_all", id = "avail", label = "availability %" }],
    ]) } },
    { type = "metric", x = 14, y = 8, width = 5, height = 5, properties = {
      title = "Sign-in (whole range)", region = var.aws_region, view = "singleValue", setPeriodToTimeRange = true, stat = "Sum", period = 300,
      metrics = [
        concat(local.dash_signin["signin-ok"], [{ id = "ok", visible = false }]),
        concat(local.dash_signin["signin-failed"], [{ id = "fail", visible = false }]),
        [{ expression = "100 * ok / (ok + fail)", id = "rate", label = "password sign-ins OK %" }],
        [{ expression = "ok + fail", id = "attempts", label = "password attempts" }],
        concat(local.dash_signin["sessions-issued"], [{ id = "sessions", label = "sign-ins, all methods" }]),
    ] } },
    { type = "log", x = 19, y = 8, width = 5, height = 5, properties = {
      title = "Active accounts (whole range)", region = var.aws_region, view = "table",
      query = <<-EOT
        SOURCE '${local.dash_logs}' | filter event = "http_request" and ispresent(account_id)
        | stats count_distinct(account_id) as active by subject_type
        | sort active desc
      EOT
    } },

    { type = "log", x = 0, y = 13, width = 8, height = 6, properties = {
      title = "Active learners per day", region = var.aws_region, view = "timeSeries",
      query = <<-EOT
        SOURCE '${local.dash_logs}' | filter event = "http_request" and subject_type = "learner"
        | stats count_distinct(account_id) as learners by bin(1d)
      EOT
    } },
    { type = "metric", x = 8, y = 13, width = 8, height = 6, properties = {
      title = "Sign-ins per day", region = var.aws_region, view = "timeSeries", stacked = false, period = 86400, stat = "Sum",
      yAxis = { left = { min = 0, label = "sign-ins" }, right = { min = 0, max = 100, label = "% OK" } },
      metrics = [
        concat(local.dash_signin["signin-ok"], [{ id = "ok", label = "password OK" }]),
        concat(local.dash_signin["signin-failed"], [{ id = "fail", label = "password refused, locked or error" }]),
        concat(local.dash_signin["sessions-issued"], [{ id = "sessions", label = "sessions started (all methods)" }]),
        [{ expression = "100 * ok / (ok + fail)", id = "rate", label = "password OK % (avg $${AVG})", yAxis = "right" }],
    ] } },
    { type = "text", x = 16, y = 13, width = 8, height = 6, properties = {
    markdown = local.kpi_cost_markdown } },

    { type = "metric", x = 0, y = 19, width = 8, height = 6, properties = {
      title = "Requests per service (per minute)", region = var.aws_region, view = "timeSeries", stacked = true, period = 60, stat = "Sum",
    metrics = [for k, d in local.tg_metric : concat(["AWS/ApplicationELB", "RequestCount"], d, [{ label = replace(k, "_", "-") }])] } },
    { type = "metric", x = 8, y = 19, width = 8, height = 6, properties = {
      title = "5xx errors per service", region = var.aws_region, view = "timeSeries", stacked = false, period = 60, stat = "Sum",
      metrics = concat(
        [for k, d in local.tg_metric : concat(["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count"], d, [{ label = replace(k, "_", "-") }])],
    [["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", local.dash_lb, { label = "load balancer itself" }]]) } },
    { type = "metric", x = 16, y = 19, width = 8, height = 6, properties = {
      title       = "p95 response time (seconds)", region = var.aws_region, view = "timeSeries", stacked = false, period = 300, stat = "p95",
      annotations = { horizontal = [{ value = 2, label = "alarm (M3)" }] },
    metrics = [for k, d in local.tg_metric : concat(["AWS/ApplicationELB", "TargetResponseTime"], d, [{ label = replace(k, "_", "-") }])] } },

    { type = "metric", x = 0, y = 25, width = 8, height = 6, properties = {
      title = "CPU % per service (average)", region = var.aws_region, view = "timeSeries", stacked = false, period = 300, stat = "Average",
    metrics = [for k, s in local.dash_services : ["AWS/ECS", "CPUUtilization", "ClusterName", aws_ecs_cluster.main.name, "ServiceName", s, { label = s }]] } },
    { type = "metric", x = 8, y = 25, width = 8, height = 6, properties = {
      title       = "Memory % per service (busiest task)", region = var.aws_region, view = "timeSeries", stacked = false, period = 300, stat = "Maximum",
      annotations = { horizontal = [{ value = 85, label = "tight" }] },
    metrics = [for k, s in local.dash_services : ["AWS/ECS", "MemoryUtilization", "ClusterName", aws_ecs_cluster.main.name, "ServiceName", s, { label = s }]] } },
    { type = "metric", x = 16, y = 25, width = 8, height = 6, properties = {
      title = "Running tasks per service", region = var.aws_region, view = "timeSeries", stacked = true, period = 60, stat = "Average",
    metrics = [for k, s in local.dash_services : ["ECS/ContainerInsights", "RunningTaskCount", "ClusterName", aws_ecs_cluster.main.name, "ServiceName", s, { label = s }]] } },

    { type = "metric", x = 0, y = 31, width = 6, height = 6, properties = {
      title = "Valkey hit rate %", region = var.aws_region, view = "timeSeries", stacked = false, period = 300, stat = "Average",
    metrics = [for n in local.dash_valkey : ["AWS/ElastiCache", "CacheHitRate", "CacheClusterId", n, { label = n }]] } },
    { type = "metric", x = 6, y = 31, width = 6, height = 6, properties = {
      title = "Valkey memory %", region = var.aws_region, view = "timeSeries", stacked = false, period = 300, stat = "Maximum",
    metrics = [for n in local.dash_valkey : ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "CacheClusterId", n, { label = n }]] } },
    { type = "metric", x = 12, y = 31, width = 6, height = 6, properties = {
      title = "NAT traffic in (GB/hour) - mostly Neon until PrivateLink", region = var.aws_region, view = "timeSeries", stacked = true, period = 3600, stat = "Sum",
    metrics = [for i, id in aws_nat_gateway.main[*].id : ["AWS/NATGateway", "BytesInFromDestination", "NatGatewayId", id, { label = "NAT ${i}" }]] } },
    { type = "metric", x = 18, y = 31, width = 6, height = 6, properties = {
      title = "Fargate vCPUs in use vs quota", region = var.aws_region, view = "timeSeries", stacked = false, period = 300,
      metrics = [
        ["AWS/Usage", "ResourceCount", "Service", "Fargate", "Type", "Resource", "Resource", "vCPU", "Class", "Standard/OnDemand", { id = "usage", stat = "Maximum", label = "vCPUs in use" }],
        [{ expression = "SERVICE_QUOTA(usage)", label = "quota", id = "quota" }],
    ] } },

    { type = "log", x = 0, y = 37, width = 12, height = 7, properties = {
      title = "Slowest pages (slow-request log)", region = var.aws_region, view = "table",
    query = "SOURCE '${local.dash_logs}' | filter logger = \"performance\" and message like /Slow request/ | parse message \"method=* path=* status=* total_ms=* db_ms=* queries=*\" as method, path, status, total_ms, db_ms, queries | stats count(*) as slow, avg(total_ms) as avg_ms, max(total_ms) as max_ms, avg(queries) as avg_queries by path | sort slow desc | limit 15" } },
    { type = "log", x = 12, y = 37, width = 12, height = 7, properties = {
      title = "Errors and warnings by service", region = var.aws_region, view = "table",
    query = "SOURCE '${local.dash_logs}' | filter level in [\"ERROR\", \"WARNING\"] | parse @logStream \"*/app/*\" as service, task | stats count(*) as n by service, logger, level | sort n desc | limit 15" } },

    # ---- Database (M9 step 36, PERF-5) ----
    { type = "text", x = 0, y = 44, width = 24, height = 1, properties = {
    markdown = "### Database (Neon): time spent waiting on the database in slow requests (over 750 ms), the code stages behind it, and Neon usage (from the M8 monitor)" } },
    { type = "log", x = 0, y = 45, width = 12, height = 6, properties = {
      title = "Database time in slow requests, per service", region = var.aws_region, view = "table",
      query = <<-EOT
        SOURCE '${local.dash_logs}' | filter logger = "performance" and message like /Slow request/
        | parse message "method=* path=* status=* total_ms=* db_ms=* queries=*" as method, path, status, total_ms, db_ms, queries
        | parse @logStream "*/app/*" as service, task
        | stats count(*) as slow, avg(db_ms) as avg_db_ms, pct(db_ms, 95) as p95_db_ms, sum(db_ms) / sum(total_ms) * 100 as db_pct, avg(queries) as avg_queries by service
        | sort slow desc
      EOT
    } },
    { type = "log", x = 12, y = 45, width = 12, height = 6, properties = {
      title = "Database time per slow request, ms (per hour)", region = var.aws_region, view = "timeSeries",
      query = <<-EOT
        SOURCE '${local.dash_logs}' | filter logger = "performance" and message like /Slow request/
        | parse message "method=* path=* status=* total_ms=* db_ms=* queries=*" as method, path, status, total_ms, db_ms, queries
        | stats avg(db_ms) as avg_db_ms, pct(db_ms, 95) as p95_db_ms by bin(1h)
      EOT
    } },
    { type = "log", x = 0, y = 51, width = 12, height = 7, properties = {
      title = "Slow database stages (coach dashboard, learner pages)", region = var.aws_region, view = "table",
    query = "SOURCE '${local.dash_logs}' | ${local.dash_db_stages_query}" } },
    { type = "metric", x = 12, y = 51, width = 6, height = 7, properties = {
      title       = "Neon data transfer, GB per hour", region = var.aws_region, view = "timeSeries", stacked = false, period = 3600, stat = "Maximum",
      annotations = { horizontal = [{ value = 100, label = "spike alarm (M8)" }] },
      metrics = [
        ["LMS/Neon", "TransferGB", "Project", local.kpi_neon_project, { label = "total (avg $${AVG})" }],
        ["LMS/Neon", "PublicTransferGB", "Project", local.kpi_neon_project, { label = "public (through NAT)" }],
        ["LMS/Neon", "PrivateTransferGB", "Project", local.kpi_neon_project, { label = "private (PrivateLink)" }],
    ] } },
    { type = "metric", x = 18, y = 51, width = 6, height = 7, properties = {
      title = "Neon compute, CU-hours per hour", region = var.aws_region, view = "timeSeries", stacked = false, period = 3600, stat = "Maximum",
    metrics = [["LMS/Neon", "ComputeUnitHours", "Project", local.kpi_neon_project, { label = "compute units (avg $${AVG}, max $${MAX})" }]] } },
  ]

  # Database time by code stage: the coach dashboard stages (query_duration_ms)
  # and the learner page projections (learner_projection_perf lines).
  # Used by the widget above and the saved query "LMS/Slow database stages".
  dash_db_stages_query = <<-EOT
    filter ispresent(query_duration_ms) or logger = "learner_api.projection_performance"
    | parse message /'projection': '(?<projection>[^']+)'.*'section': '(?<section>[^']+)', 'duration_ms': [0-9.]+, 'query_count': (?<stage_queries>[0-9]+), 'db_duration_ms': (?<stage_db_ms>[0-9.]+)/
    | fields coalesce(stage, concat(projection, " / ", section)) as db_stage, coalesce(query_duration_ms, stage_db_ms) as db_ms, coalesce(query_count, stage_queries) as queries
    | filter ispresent(db_ms)
    | stats count(*) as n, sum(db_ms) / 1000 as total_db_s, avg(db_ms) as avg_db_ms, pct(db_ms, 95) as p95_db_ms, avg(queries) as avg_queries by logger, db_stage
    | sort total_db_s desc
    | limit 25
  EOT
}

resource "aws_cloudwatch_dashboard" "overview" {
  dashboard_name = "${local.name}-overview"
  dashboard_body = jsonencode({ widgets = local.dash_widgets })
}

output "dashboard_url" {
  value = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards/dashboard/${aws_cloudwatch_dashboard.overview.dashboard_name}"
}

# ---- Saved Logs Insights queries (CloudWatch > Logs Insights > Saved queries) ----
resource "aws_cloudwatch_query_definition" "lms_1" {
  name            = "LMS/Slowest endpoints"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter logger = "performance" and message like /Slow request/
    | parse message "method=* path=* status=* total_ms=* db_ms=* queries=*" as method, path, status, total_ms, db_ms, queries
    | stats count(*) as slow_requests, avg(total_ms) as avg_ms, max(total_ms) as max_ms, avg(db_ms) as avg_db_ms, avg(queries) as avg_queries by path
    | sort slow_requests desc
    | limit 25
  EOT
}

resource "aws_cloudwatch_query_definition" "lms_2" {
  name            = "LMS/Errors and warnings by service"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter level in ["ERROR", "WARNING"]
    | parse @logStream "*/app/*" as service, task
    | stats count(*) as n by service, logger, level
    | sort n desc
    | limit 30
  EOT
}

resource "aws_cloudwatch_query_definition" "lms_3" {
  name            = "LMS/Recent errors (details)"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    fields @timestamp, @logStream, logger, message, @message
    | filter level = "ERROR" or @message like /Traceback/
    | sort @timestamp desc
    | limit 50
  EOT
}

# Coach dashboard stages and (since M9) learner page projections
resource "aws_cloudwatch_query_definition" "lms_4" {
  name            = "LMS/Slow database stages"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = local.dash_db_stages_query
}

resource "aws_cloudwatch_query_definition" "lms_5" {
  name            = "LMS/5xx responses by path"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter @message like /HTTP\/1.1" 5\d\d/
    | parse @message '"* * HTTP/1.1" * ' as method, path, status
    | parse @logStream "*/app/*" as service, task
    | stats count(*) as n by service, status, path
    | sort n desc
    | limit 30
  EOT
}

resource "aws_cloudwatch_query_definition" "lms_6" {
  name            = "LMS/Deploys and pending migrations"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter @message like /PENDING_MIGRATIONS|MIGRATIONS_UP_TO_DATE|MIGRATION_CHECK_FAILED/
    | parse @logStream "*/app/*" as service, task
    | display @timestamp, service, @message
    | sort @timestamp desc
    | limit 50
  EOT
}
