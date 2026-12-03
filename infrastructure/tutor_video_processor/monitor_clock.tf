# Independent repair-monitor clock for the verified London installation.
# Activation does not change ECS, the existing reader role or parent state.
variable "video_monitor_clock_enabled" {
  description = "Enable only after the dedicated GitHub App and secret are verified and this plan is reviewed."
  type        = bool
  default     = true
}

variable "video_monitor_clock_key_secret_enabled" {
  description = "Bootstrap dedicated secret metadata first; put its private key in Secrets Manager outside Terraform state."
  type        = bool
  default     = true
}

variable "video_monitor_clock_app_id" {
  description = "Dedicated GitHub App client ID (recommended) or numeric app ID; not a credential."
  type        = string
  default     = "Iv23liQDWlqNmGwrjtfH"
  validation {
    condition     = var.video_monitor_clock_app_id == "" || can(regex("^([1-9][0-9]*|Iv[0-9A-Za-z.]+)$", var.video_monitor_clock_app_id))
    error_message = "Use a GitHub App client ID or numeric app ID."
  }
}

variable "video_monitor_clock_installation_id" {
  description = "Installation of that App restricted to aiteamKBC/LMS_v2."
  type        = string
  default     = "188566151"
  validation {
    condition     = var.video_monitor_clock_installation_id == "" || can(regex("^[1-9][0-9]*$", var.video_monitor_clock_installation_id))
    error_message = "Use the numeric GitHub App installation ID."
  }
}

variable "video_monitor_clock_package_path" {
  description = "Optional generated ZIP override; defaults outside Git to the repository parent's .lms-infrastructure-assets directory."
  type        = string
  default     = ""
}

locals {
  clock_package_path = var.video_monitor_clock_package_path != "" ? var.video_monitor_clock_package_path : "${path.module}/../../../.lms-infrastructure-assets/video-monitor-clock.zip"
  clock_count        = var.video_monitor_clock_enabled ? 1 : 0
  clock_secret_count = var.video_monitor_clock_key_secret_enabled || var.video_monitor_clock_enabled ? 1 : 0
  clock_name         = "lms-staging-video-monitor-clock"
  clock_api          = jsondecode(file("${path.module}/monitor_clock_api_baseline.json"))
  clock_secret_actions = toset(flatten([
    for item in local.clock_api.Policies[0].Policy.Statement : [
      for action in item.Action : action if action == "secretsmanager:GetSecretValue"
    ] if item.Effect == "Allow"
  ]))
  clock_tags = { ManagedBy = "Terraform", Purpose = "Video worker repair monitor clock only" }
}

resource "aws_secretsmanager_secret" "video_monitor_clock" {
  count                   = local.clock_secret_count
  name                    = "lms-staging/video-monitor-github-app"
  description             = "Dedicated GitHub App private key for the video worker monitor clock only; JSON private_key field."
  recovery_window_in_days = 30
  # Use the AWS managed Secrets Manager key; no broad customer-KMS grant.
  tags = local.clock_tags
  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = terraform.workspace == "london"
      error_message = "Use only the existing scoped processor london workspace."
    }
  }
}

# List version IDs/stages only. Unlike secret_version, this data source never
# reads private_key/SecretString into Terraform state or a saved plan.
data "aws_secretsmanager_secret_versions" "video_monitor_clock" {
  count     = local.clock_count
  secret_id = aws_secretsmanager_secret.video_monitor_clock[0].id
  lifecycle {
    postcondition {
      condition     = anytrue([for version in self.versions : contains(version.version_stages, "AWSCURRENT")])
      error_message = "Bootstrap the dedicated secret metadata and store the GitHub App key in Secrets Manager before clock activation."
    }
  }
}

resource "aws_sqs_queue" "video_monitor_clock_failures" {
  count                     = local.clock_count
  name                      = "${local.clock_name}-failures"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
  tags                      = local.clock_tags
}

resource "aws_cloudwatch_log_group" "video_monitor_clock" {
  count             = local.clock_count
  name              = "/aws/lambda/${local.clock_name}"
  retention_in_days = 14
  tags              = local.clock_tags
}

resource "aws_iam_role" "video_monitor_clock" {
  count = local.clock_count
  name  = local.clock_name
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
  tags = local.clock_tags
}

resource "aws_iam_role_policy" "video_monitor_clock" {
  count = local.clock_count
  name  = "dedicated-app-key-and-clock-logs"
  role  = aws_iam_role.video_monitor_clock[0].id
  policy = jsonencode({
    Version = local.clock_api.Policies[0].Policy.Version
    Statement = [
      { Effect = "Allow", Action = sort(tolist(local.clock_secret_actions)), Resource = aws_secretsmanager_secret.video_monitor_clock[0].arn },
      # Lambda runtime/service permissions, separate from generated SDK access.
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.video_monitor_clock[0].arn}:*" },
      { Effect = "Allow", Action = ["sqs:SendMessage"], Resource = aws_sqs_queue.video_monitor_clock_failures[0].arn }
    ]
  })
  lifecycle {
    precondition {
      condition     = local.clock_secret_actions == toset(["secretsmanager:GetSecretValue"])
      error_message = "The generated baseline must include only the selected secret read."
    }
  }
}

resource "aws_lambda_function" "video_monitor_clock" {
  count            = local.clock_count
  function_name    = local.clock_name
  role             = aws_iam_role.video_monitor_clock[0].arn
  runtime          = "nodejs24.x"
  architectures    = ["arm64"]
  handler          = "index.handler"
  filename         = local.clock_package_path
  source_code_hash = var.video_monitor_clock_enabled ? filebase64sha256(local.clock_package_path) : null
  memory_size      = 128
  timeout          = 35
  # This account has a 10-concurrency Lambda quota. Reserving even 1 would fail
  # its required unreserved floor; keep the account quota/reservations intact.
  # GitHub's existing monitor concurrency group serializes actual collection.
  environment {
    variables = {
      GITHUB_APP_ID             = var.video_monitor_clock_app_id
      GITHUB_INSTALLATION_ID    = var.video_monitor_clock_installation_id
      GITHUB_APP_KEY_SECRET_ARN = data.aws_secretsmanager_secret_versions.video_monitor_clock[0].secret_arn
    }
  }
  dead_letter_config {
    target_arn = aws_sqs_queue.video_monitor_clock_failures[0].arn
  }
  tags       = local.clock_tags
  depends_on = [aws_iam_role_policy.video_monitor_clock, aws_cloudwatch_log_group.video_monitor_clock]
  lifecycle {
    precondition {
      condition = (terraform.workspace == "london" && var.video_monitor_clock_app_id != "" &&
      var.video_monitor_clock_installation_id != "")
      error_message = "Clock activation requires the scoped london workspace and the verified dedicated App IDs/secret ARN."
    }
  }
}

resource "aws_lambda_function_event_invoke_config" "video_monitor_clock" {
  count                        = local.clock_count
  function_name                = aws_lambda_function.video_monitor_clock[0].function_name
  maximum_event_age_in_seconds = 900
  maximum_retry_attempts       = 2
}

resource "aws_scheduler_schedule_group" "video_monitor_clock" {
  count = local.clock_count
  name  = local.clock_name
  tags  = local.clock_tags
}

resource "aws_iam_role" "video_monitor_clock_schedule" {
  count = local.clock_count
  name  = "${local.clock_name}-schedule"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "scheduler.amazonaws.com" }
      Condition = { StringEquals = {
        "aws:SourceAccount" = "824892928722"
        # Scheduler supplies its GROUP ARN, not an individual schedule ARN.
        "aws:SourceArn" = aws_scheduler_schedule_group.video_monitor_clock[0].arn
      } }
    }]
  })
  tags = local.clock_tags
}

resource "aws_iam_role_policy" "video_monitor_clock_schedule" {
  count = local.clock_count
  name  = "invoke-only-video-monitor-clock"
  role  = aws_iam_role.video_monitor_clock_schedule[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["lambda:InvokeFunction"], Resource = aws_lambda_function.video_monitor_clock[0].arn },
      { Effect = "Allow", Action = ["sqs:SendMessage"], Resource = aws_sqs_queue.video_monitor_clock_failures[0].arn }
    ]
  })
}

resource "aws_scheduler_schedule" "video_monitor_clock" {
  count                        = local.clock_count
  name                         = local.clock_name
  group_name                   = aws_scheduler_schedule_group.video_monitor_clock[0].name
  schedule_expression          = "cron(4,19,34,49 * * * ? *)"
  schedule_expression_timezone = "UTC"
  state                        = "ENABLED"
  flexible_time_window { mode = "OFF" }
  target {
    arn      = aws_lambda_function.video_monitor_clock[0].arn
    role_arn = aws_iam_role.video_monitor_clock_schedule[0].arn
    # Keep the context token literal: jsonencode escapes < and >, preventing
    # Scheduler's raw-template substitution before Lambda receives the JSON.
    input = "{\"scheduled_time\":\"<aws.scheduler.scheduled-time>\"}"
    retry_policy {
      maximum_event_age_in_seconds = 900
      maximum_retry_attempts       = 2
    }
    dead_letter_config { arn = aws_sqs_queue.video_monitor_clock_failures[0].arn }
  }
  depends_on = [aws_iam_role_policy.video_monitor_clock_schedule, aws_lambda_function_event_invoke_config.video_monitor_clock]
}

resource "aws_cloudwatch_metric_alarm" "video_monitor_clock_errors" {
  count               = local.clock_count
  alarm_name          = "${local.clock_name}-errors"
  alarm_description   = "Inspect sanitized Lambda logs and the clock failure queue; this role cannot read media or application secrets."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.video_monitor_clock[0].function_name }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  tags                = local.clock_tags
}

resource "aws_cloudwatch_metric_alarm" "video_monitor_clock_missing" {
  count               = local.clock_count
  alarm_name          = "${local.clock_name}-missing-ticks"
  alarm_description   = "No clock invocation in at least two of three 15-minute slots. This does not measure GitHub runner start latency."
  namespace           = "AWS/Lambda"
  metric_name         = "Invocations"
  dimensions          = { FunctionName = aws_lambda_function.video_monitor_clock[0].function_name }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  tags                = local.clock_tags
}

output "video_monitor_clock_function_name" {
  value = var.video_monitor_clock_enabled ? aws_lambda_function.video_monitor_clock[0].function_name : null
}

output "video_monitor_clock_key_secret_arn" {
  description = "Dedicated secret metadata ARN; private key value is never managed or read by Terraform."
  value       = try(aws_secretsmanager_secret.video_monitor_clock[0].arn, null)
}
