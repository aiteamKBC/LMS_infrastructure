# ------------------------------------------------------------
# OPS-8 / PERF-5: workload KPIs and database metrics (improvement plan,
# M9 step 36). The dashboard widgets are in dashboard.tf (m9/dashboard.patch).
#
#   Sign-in metrics  3 log metric filters -> CloudWatch namespace LMS/KPI
#                    SignInSucceeded / SignInFailed: password sign-ins
#                      (POST /login_api/login/, from the app's http_request line)
#                    SessionsIssued: sessions started by any sign-in method
#                      (password and Microsoft, from login.sessions)
#   Saved queries    "LMS/KPI ..." and "LMS/DB ..." (Logs Insights > Saved queries)
#   Monthly figures  var.kpi_monthly_costs -> "Cost per active learner" text
#                    on the dashboard, filled in at the monthly cost review
#
# No app change needed: every field used here is already in the JSON logs
# (backend config/observability.py, login/sessions.py, config/performance.py).
# Cost: ~$0.90/month for the 3 metrics. The Logs Insights widgets bill per GB
# scanned each time the dashboard loads: about $0.08 for a 1-week range.
# ------------------------------------------------------------

variable "kpi_monthly_costs" {
  description = "Monthly cost review (COST-5, SUS-7), one entry per month, oldest first. Keep the values in a git-ignored tfvars file: the repository is public."
  type = list(object({
    month           = string           # "2026-11"
    aws_usd         = number           # Cost Explorer: usage, before credits and tax
    neon_usd        = number           # Neon invoice for the month
    bunny_usd       = number           # Bunny invoice for the month
    active_learners = number           # saved query "LMS/KPI Active accounts in time range", whole month
    vcpu_hours      = optional(number) # Fargate vCPU-hours (Cost Explorer); leave out to show "-"
  }))
  default = []

  validation {
    condition     = alltrue([for m in var.kpi_monthly_costs : can(regex("^20[0-9]{2}-[01][0-9]$", m.month)) && m.active_learners > 0])
    error_message = "Each kpi_monthly_costs entry needs month as YYYY-MM and active_learners above 0."
  }
}

locals {
  kpi_namespace = "LMS/KPI"

  # The same Neon project as var.neon_project_id in M8 (external_health.tf).
  # The M8 monitor publishes LMS/Neon metrics with this Project dimension.
  kpi_neon_project = "green-term-97168878"

  # M8's sign-in canary (external_health.tf, name "lms-${each.key}"). It signs
  # in every 5 minutes; the dashboard takes those sign-ins off the counts.
  kpi_signin_canary = "lms-signin"

  # Log line -> metric. Each matching line counts 1.
  kpi_log_metrics = {
    signin-ok = {
      metric  = "SignInSucceeded"
      pattern = "{ ($.event = \"http_request\") && ($.path = \"/login_api/login/\") && ($.status_code = 200) }"
    }
    # 401 wrong password / unknown account, 423 locked, 429 throttled, 5xx error.
    # 400 (empty form) is left out: the browser form normally prevents it.
    signin-failed = {
      metric  = "SignInFailed"
      pattern = "{ ($.event = \"http_request\") && ($.path = \"/login_api/login/\") && (($.status_code = 401) || ($.status_code = 423) || ($.status_code = 429) || ($.status_code >= 500)) }"
    }
    sessions-issued = {
      metric  = "SessionsIssued"
      pattern = "{ $.event = \"session.issued\" }"
    }
  }

  # Text widget: the last 6 months of the monthly cost review
  kpi_cost_months = slice(var.kpi_monthly_costs, max(0, length(var.kpi_monthly_costs) - 6), length(var.kpi_monthly_costs))
  kpi_cost_rows = [for m in local.kpi_cost_months : format(
    "| %s | %.0f | %.0f | %.0f | %.0f | **%.2f** | %s |",
    m.month, m.aws_usd, m.neon_usd, m.bunny_usd, m.active_learners,
    (m.aws_usd + m.neon_usd + m.bunny_usd) / m.active_learners,
    m.vcpu_hours == null ? "-" : format("%.1f", m.vcpu_hours / m.active_learners),
  )]
  kpi_cost_header = [
    "| Month | AWS $ | Neon $ | Bunny $ | Learners | **$ per learner** | vCPU-h per learner |",
    "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
  ]
  kpi_cost_empty = ["No month recorded yet. At the monthly cost review (step 38), add the month to `kpi_monthly_costs` and apply. How: improvement-plan/m9/KPIS.md."]
  kpi_cost_table = length(local.kpi_cost_rows) == 0 ? tolist(local.kpi_cost_empty) : concat(local.kpi_cost_header, local.kpi_cost_rows)
  kpi_cost_markdown = join("\n", concat(
    ["### Cost per active learner (monthly review)", ""],
    local.kpi_cost_table,
    ["", "Goal: lower every month. AWS = usage before credits and tax. Learners = distinct learners who used the LMS that month."],
  ))
}

resource "aws_cloudwatch_log_metric_filter" "kpi" {
  for_each = local.kpi_log_metrics

  name           = "${local.name}-kpi-${each.key}"
  log_group_name = aws_cloudwatch_log_group.api.name
  pattern        = each.value.pattern

  metric_transformation {
    name          = each.value.metric
    namespace     = local.kpi_namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

# ---- Saved Logs Insights queries (CloudWatch > Logs Insights > Saved queries) ----
resource "aws_cloudwatch_query_definition" "lms_7" {
  name            = "LMS/KPI Active learners per day"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter event = "http_request" and subject_type = "learner"
    | stats count_distinct(account_id) as active_learners, count(*) as requests by bin(1d) as day
    | sort day desc
  EOT
}

# Monthly review: set the time range to the whole month, then run
resource "aws_cloudwatch_query_definition" "lms_8" {
  name            = "LMS/KPI Active accounts in time range"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter event = "http_request" and ispresent(account_id)
    | stats count_distinct(account_id) as active_accounts, count(*) as requests by subject_type
    | sort active_accounts desc
  EOT
}

resource "aws_cloudwatch_query_definition" "lms_9" {
  name            = "LMS/KPI Sign-in results"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter (event = "http_request" and path in ["/login_api/login/", "/login_api/microsoft/callback/", "/login_api/reset-password/", "/login_api/accept-invitation/"]) or event = "session.issued"
    | stats count(*) as n by event, path, status_code
    | sort n desc
  EOT
}

# Every request (not only slow ones): where the servers spend their time.
# Ids are cut from the path, so /x/commercial/530/ counts as /x/commercial.
resource "aws_cloudwatch_query_definition" "lms_10" {
  name            = "LMS/KPI Server time per route"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter event = "http_request"
    | parse path /^(?<route>(\/[a-z_-]+(?=\/|$))+)/
    | parse @logStream "*/app/*" as service, task
    | stats count(*) as requests, pct(latency_ms, 50) as p50_ms, pct(latency_ms, 95) as p95_ms, sum(latency_ms) / 1000 as total_s by service, route
    | sort total_s desc
    | limit 30
  EOT
}

resource "aws_cloudwatch_query_definition" "lms_11" {
  name            = "LMS/DB Database time per service (slow requests)"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = <<-EOT
    filter logger = "performance" and message like /Slow request/
    | parse message "method=* path=* status=* total_ms=* db_ms=* queries=*" as method, path, status, total_ms, db_ms, queries
    | parse @logStream "*/app/*" as service, task
    | stats count(*) as slow_requests, avg(total_ms) as avg_ms, avg(db_ms) as avg_db_ms, pct(db_ms, 95) as p95_db_ms, sum(db_ms) / sum(total_ms) * 100 as db_share_pct, avg(queries) as avg_queries by service
    | sort slow_requests desc
  EOT
}
