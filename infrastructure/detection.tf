# ------------------------------------------------------------
# SEC-6: threat detection (improvement plan, M3 step 14). All in eu-west-2.
#
#   GuardDuty        threat detection from CloudTrail, VPC and DNS activity
#   Security Hub     AWS Foundational Security Best Practices checks
#   AWS Config       records resource settings (Security Hub needs it)
#   Access Analyzer  public/cross-account access + unused access
#
# GuardDuty findings of severity 7+ (High/Critical) are emailed through the
# alerts topic. Security Hub findings are NOT emailed by default: the first
# scan raises many findings at once. Review them in the console weekly, then
# set securityhub_email_findings = true once the backlog is cleared.
# ------------------------------------------------------------

variable "guardduty_ecs_runtime_monitoring" {
  description = "Add GuardDuty's runtime agent to Fargate tasks (adds a small sidecar to every task; enable after checking task memory headroom)"
  type        = bool
  default     = false
}

variable "securityhub_email_findings" {
  description = "Email new HIGH/CRITICAL Security Hub findings through the alerts topic"
  type        = bool
  default     = false
}

data "aws_caller_identity" "detection" {}

# ---- GuardDuty ----
resource "aws_guardduty_detector" "main" {
  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"
}

resource "aws_guardduty_detector_feature" "runtime" {
  detector_id = aws_guardduty_detector.main.id
  name        = "RUNTIME_MONITORING"
  status      = var.guardduty_ecs_runtime_monitoring ? "ENABLED" : "DISABLED"

  additional_configuration {
    name   = "ECS_FARGATE_AGENT_MANAGEMENT"
    status = var.guardduty_ecs_runtime_monitoring ? "ENABLED" : "DISABLED"
  }

  # AWS always reports these too; declared so plans stay clean (no EC2/EKS here)
  additional_configuration {
    name   = "EC2_AGENT_MANAGEMENT"
    status = "DISABLED"
  }
  additional_configuration {
    name   = "EKS_ADDON_MANAGEMENT"
    status = "DISABLED"
  }
}

# ---- AWS Config (resource history; Security Hub's checks depend on it) ----
resource "aws_iam_service_linked_role" "config" {
  aws_service_name = "config.amazonaws.com"
}

resource "aws_config_configuration_recorder" "main" {
  name     = "${local.name}-recorder"
  role_arn = aws_iam_service_linked_role.config.arn

  recording_group {
    all_supported                 = true
    include_global_resource_types = false
  }

  # Daily snapshots instead of recording every change: ECS deploys change
  # task definitions many times a day, and continuous recording bills each one
  recording_mode {
    recording_frequency = "DAILY"
  }
}

resource "aws_config_delivery_channel" "main" {
  name           = "${local.name}-delivery"
  s3_bucket_name = aws_s3_bucket.logs.id
  s3_key_prefix  = "config"

  snapshot_delivery_properties {
    delivery_frequency = "TwentyFour_Hours"
  }

  depends_on = [aws_config_configuration_recorder.main, aws_s3_bucket_policy.logs]
}

resource "aws_config_configuration_recorder_status" "main" {
  name       = aws_config_configuration_recorder.main.name
  is_enabled = true

  depends_on = [aws_config_delivery_channel.main]
}

# ---- Security Hub ----
resource "aws_securityhub_account" "main" {
  enable_default_standards = false
  auto_enable_controls     = true
}

resource "aws_securityhub_standards_subscription" "fsbp" {
  standards_arn = "arn:aws:securityhub:${var.aws_region}::standards/aws-foundational-security-best-practices/v/1.0.0"

  depends_on = [aws_securityhub_account.main, aws_config_configuration_recorder_status.main]
}

# ---- IAM Access Analyzer ----
resource "aws_accessanalyzer_analyzer" "external" {
  analyzer_name = "${local.name}-external-access"
  type          = "ACCOUNT"
}

resource "aws_accessanalyzer_analyzer" "unused" {
  analyzer_name = "${local.name}-unused-access"
  type          = "ACCOUNT_UNUSED_ACCESS"

  configuration {
    unused_access {
      unused_access_age = 90
    }
  }
}

# ---- Findings -> email (through the alerts topic) ----
resource "aws_cloudwatch_event_rule" "guardduty_high" {
  name        = "${local.name}-guardduty-high"
  description = "GuardDuty findings of severity 7 or more"
  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Finding"]
    detail        = { severity = [{ numeric = [">=", 7] }] }
  })
}

resource "aws_cloudwatch_event_target" "guardduty_high" {
  rule = aws_cloudwatch_event_rule.guardduty_high.name
  arn  = aws_sns_topic.alerts.arn
}

resource "aws_cloudwatch_event_rule" "securityhub_high" {
  count       = var.securityhub_email_findings ? 1 : 0
  name        = "${local.name}-securityhub-high"
  description = "New HIGH/CRITICAL Security Hub findings"
  event_pattern = jsonencode({
    source        = ["aws.securityhub"]
    "detail-type" = ["Security Hub Findings - Imported"]
    detail = {
      findings = {
        Severity    = { Label = ["HIGH", "CRITICAL"] }
        Workflow    = { Status = ["NEW"] }
        RecordState = ["ACTIVE"]
      }
    }
  })
}

resource "aws_cloudwatch_event_target" "securityhub_high" {
  count = var.securityhub_email_findings ? 1 : 0
  rule  = aws_cloudwatch_event_rule.securityhub_high[0].name
  arn   = aws_sns_topic.alerts.arn
}

# The alerts topic must accept messages from EventBridge (only these rules)
# as well as this account's CloudWatch alarms (the default statement)
data "aws_iam_policy_document" "alerts_topic" {
  statement {
    sid       = "AccountOwnerAccess"
    actions   = ["SNS:Publish", "SNS:Subscribe", "SNS:GetTopicAttributes", "SNS:SetTopicAttributes", "SNS:ListSubscriptionsByTopic", "SNS:Receive", "SNS:AddPermission", "SNS:RemovePermission", "SNS:DeleteTopic"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceOwner"
      values   = [data.aws_caller_identity.detection.account_id]
    }
  }
  statement {
    sid       = "EventBridgeFindings"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values = concat(
        [aws_cloudwatch_event_rule.guardduty_high.arn],
        aws_cloudwatch_event_rule.securityhub_high[*].arn,
        aws_cloudwatch_event_rule.inspector_critical[*].arn,
      )
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts_topic.json
}
