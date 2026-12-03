# ------------------------------------------------------------
# OPS-5: see Neon and Bunny health in CloudWatch (improvement plan, M8
# step 33). All in eu-west-2; alarms go to the alerts topic.
#
#   neon monitor   Lambda, every 15 min: Neon data transfer and compute per
#                  hour -> CloudWatch (LMS/Neon). Alarm on a transfer spike
#                  (19-20 Nov: ~350 GB/hour; normal: ~11-24 GB/hour for
#                  production, plus lms-ideal-architecture's ~30-37 GB/hour)
#   sign-in canary every 5 min: sign in, /login_api/me/, sign out
#   video canary   every 5 min: one course video's Bunny player page
#
# Two phases, because the secrets need values before anything runs:
#   1. apply as is: creates the two empty secrets (monitoring_enabled = false)
#   2. put the values in (runbook step 33), set monitoring_enabled = true
#      and canary_video_url, apply again
#
# Cost: ~$21/month for the two canaries (8,640 runs each at $0.0012),
# ~$1 for the Lambda, logs and metrics, $0.80 for the two secrets.
# ------------------------------------------------------------

variable "monitoring_enabled" {
  description = "Run the Neon monitor and the canaries (set true once their secrets have values)"
  type        = bool
  default     = false
}

variable "neon_org_id" {
  description = "Neon organization that owns the LMS project"
  type        = string
  default     = "org-falling-sea-18071422"
}

variable "neon_project_id" {
  description = "Neon project of the LMS database"
  type        = string
  default     = "green-term-97168878"
}

variable "neon_transfer_alarm_gb_per_hour" {
  description = "Alarm when Neon data transfer (public + private) passes this many GB in an hour"
  type        = number
  default     = 100
}

variable "canary_video_url" {
  description = "Embed URL of one stable course video (https://iframe.mediadelivery.net/embed/<library>/<video-id>); empty = no video canary"
  type        = string
  default     = ""

  validation {
    condition     = var.canary_video_url == "" || can(regex("^https://iframe\\.mediadelivery\\.net/embed/[0-9]+/[0-9a-fA-F-]{36}", var.canary_video_url))
    error_message = "canary_video_url must be a Bunny embed URL like https://iframe.mediadelivery.net/embed/798153/<video-id>."
  }
}

locals {
  monitor_name = "${local.name}-neon-monitor"
  canaries = var.monitoring_enabled ? merge(
    { signin = { file = "login.js", env = { CANARY_SECRET_ID = aws_secretsmanager_secret.canary_login.arn } } },
    var.canary_video_url == "" ? {} : { video = { file = "video.js", env = { VIDEO_URL = var.canary_video_url, EXPECT_TEXT = "" } } },
  ) : {}
}

# ---- Secrets (values are put in by hand, never in Terraform) ----
resource "aws_secretsmanager_secret" "neon_monitor" {
  name        = "${local.name}/neon-monitor"
  description = "Neon API key (plain string) for the usage monitor Lambda"
}

resource "aws_secretsmanager_secret" "canary_login" {
  name        = "${local.name}/canary-login"
  description = "Monitoring account for the sign-in canary: {\"email\": ..., \"password\": ...}"
}

# ---- Neon monitor (Lambda) ----
data "archive_file" "neon_monitor" {
  type        = "zip"
  source_file = "${path.module}/neon_monitor/handler.py"
  output_path = "${path.module}/.build/neon_monitor.zip"
}

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "neon_monitor" {
  name               = local.monitor_name
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

data "aws_iam_policy_document" "neon_monitor" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.neon_monitor.arn]
  }
  statement {
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["LMS/Neon"]
    }
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.neon_monitor.arn}:*"]
  }
}

resource "aws_iam_role_policy" "neon_monitor" {
  name   = "neon-monitor"
  role   = aws_iam_role.neon_monitor.id
  policy = data.aws_iam_policy_document.neon_monitor.json
}

resource "aws_cloudwatch_log_group" "neon_monitor" {
  name              = "/aws/lambda/${local.monitor_name}"
  retention_in_days = 30
}

resource "aws_lambda_function" "neon_monitor" {
  function_name    = local.monitor_name
  description      = "Neon data transfer and compute per hour -> CloudWatch LMS/Neon"
  role             = aws_iam_role.neon_monitor.arn
  runtime          = "python3.13"
  handler          = "handler.handler"
  filename         = data.archive_file.neon_monitor.output_path
  source_code_hash = data.archive_file.neon_monitor.output_base64sha256
  timeout          = 60
  memory_size      = 128

  environment {
    variables = {
      NEON_API_KEY_SECRET = aws_secretsmanager_secret.neon_monitor.arn
      NEON_ORG_ID         = var.neon_org_id
      NEON_PROJECT_ID     = var.neon_project_id
    }
  }

  depends_on = [aws_cloudwatch_log_group.neon_monitor, aws_iam_role_policy.neon_monitor]
}

resource "aws_cloudwatch_event_rule" "neon_monitor" {
  name                = local.monitor_name
  description         = "Run the Neon usage monitor every 15 minutes"
  schedule_expression = "rate(15 minutes)"
  state               = var.monitoring_enabled ? "ENABLED" : "DISABLED"
}

resource "aws_cloudwatch_event_target" "neon_monitor" {
  rule = aws_cloudwatch_event_rule.neon_monitor.name
  arn  = aws_lambda_function.neon_monitor.arn
}

resource "aws_lambda_permission" "neon_monitor" {
  statement_id  = "AllowEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.neon_monitor.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.neon_monitor.arn
}

resource "aws_cloudwatch_metric_alarm" "neon_transfer" {
  count = var.monitoring_enabled ? 1 : 0

  alarm_name          = "${local.name}-neon-transfer-spike"
  alarm_description   = "Neon data transfer is above ${var.neon_transfer_alarm_gb_per_hour} GB in an hour (normal: about 40-60). Check the Neon console (Monitoring) and the 'database/cost spike' playbook."
  namespace           = "LMS/Neon"
  metric_name         = "TransferGB"
  dimensions          = { Project = var.neon_project_id }
  statistic           = "Maximum"
  period              = 900
  evaluation_periods  = 1
  threshold           = var.neon_transfer_alarm_gb_per_hour
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions
}

# The monitor itself stops (bad API key, Neon API change): no runs for 1 hour
resource "aws_cloudwatch_metric_alarm" "neon_monitor_stale" {
  count = var.monitoring_enabled ? 1 : 0

  alarm_name          = "${local.name}-neon-monitor-stale"
  alarm_description   = "The Neon usage monitor hasn't reported for an hour, so Neon spikes would go unnoticed. Check the Lambda's log (/aws/lambda/${local.monitor_name}) and the API key in ${aws_secretsmanager_secret.neon_monitor.name}."
  namespace           = "LMS/Neon"
  metric_name         = "MonitorRuns"
  dimensions          = { Project = var.neon_project_id }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 4
  datapoints_to_alarm = 4
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions
}

# ---- Canaries (CloudWatch Synthetics) ----
data "archive_file" "canary" {
  for_each    = local.canaries
  type        = "zip"
  output_path = "${path.module}/.build/canary-${each.key}.zip"

  source {
    content  = file("${path.module}/canaries/${each.value.file}")
    filename = "nodejs/node_modules/${each.value.file}"
  }
}

resource "aws_iam_role" "canary" {
  name               = "${local.name}-canary"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

data "aws_iam_policy_document" "canary" {
  statement {
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${aws_s3_bucket.logs.arn}/canary/*"]
  }
  statement {
    actions   = ["s3:GetBucketLocation"]
    resources = [aws_s3_bucket.logs.arn]
  }
  statement {
    actions   = ["s3:ListAllMyBuckets"]
    resources = ["*"]
  }
  statement {
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/cwsyn-*"]
  }
  statement {
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["CloudWatchSynthetics"]
    }
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.canary_login.arn]
  }
}

resource "aws_iam_role_policy" "canary" {
  name   = "canary"
  role   = aws_iam_role.canary.id
  policy = data.aws_iam_policy_document.canary.json
}

resource "aws_synthetics_canary" "main" {
  for_each = local.canaries

  name                 = "lms-${each.key}" # max 21 characters
  artifact_s3_location = "s3://${aws_s3_bucket.logs.id}/canary/${each.key}/"
  execution_role_arn   = aws_iam_role.canary.arn
  runtime_version      = "syn-nodejs-puppeteer-19.1"
  handler              = "${trimsuffix(each.value.file, ".js")}.handler"
  zip_file             = data.archive_file.canary[each.key].output_path
  start_canary         = true
  delete_lambda        = true # remove the canary's function when the canary is removed

  success_retention_period = 7
  failure_retention_period = 30

  schedule {
    expression = "rate(5 minutes)"
  }

  run_config {
    timeout_in_seconds    = 60
    memory_in_mb          = 960
    environment_variables = merge({ SITE_URL = "https://${var.domain_name}" }, each.value.env)
  }

  depends_on = [aws_iam_role_policy.canary]
}

resource "aws_cloudwatch_metric_alarm" "canary" {
  for_each = local.canaries

  alarm_name          = "${local.name}-canary-${each.key}"
  alarm_description   = each.key == "signin" ? "The sign-in check failed twice in 15 minutes: learners may not be able to sign in. See the 'site down' playbook; the canary's screenshots/logs are in CloudWatch > Synthetics." : "The course video check failed twice in 15 minutes: Bunny video may be down or blocking the LMS. Check status.bunny.net and the Bunny library's allowed referrers."
  namespace           = "CloudWatchSynthetics"
  metric_name         = "SuccessPercent"
  dimensions          = { CanaryName = aws_synthetics_canary.main[each.key].name }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = 100
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alert_actions
  ok_actions          = local.alert_actions
}
