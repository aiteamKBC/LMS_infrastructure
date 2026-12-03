# ------------------------------------------------------------
# SEC-9: Amazon Inspector scanning of the backend images in ECR
# (improvement plan, M8 step 30). eu-west-2.
#
# The CI gate (Trivy) checks an image once, when it's built. Inspector keeps
# re-checking the stored images as new vulnerabilities are published, so a
# problem found in the image that's already live shows up without a deploy.
# Enabling it switches the ECR registry from basic to enhanced scanning.
#
# Cost: $0.09 per image pushed (first scan) plus $0.01 per automatic rescan.
# ~150 pushes/month and the 20 kept images => roughly $15-25/month.
# Limit how long images are rescanned (see the M8 runbook, step 30):
#   aws inspector2 update-configuration --ecr-configuration \
#     rescanDuration=DAYS_30,pullDateRescanDuration=DAYS_14,pullDateRescanMode=LAST_PULL_DATE
#
# Emails: CRITICAL findings go to the alerts topic only after
# inspector_email_findings = true. Leave it off until the first scan's
# findings have been reviewed, or the first scan sends a burst of emails.
# ------------------------------------------------------------

variable "inspector_email_findings" {
  description = "Email new CRITICAL Inspector findings (ECR images) through the alerts topic"
  type        = bool
  default     = false
}

resource "aws_inspector2_enabler" "ecr" {
  account_ids    = [data.aws_caller_identity.current.account_id]
  resource_types = ["ECR"]
}

resource "aws_cloudwatch_event_rule" "inspector_critical" {
  count       = var.inspector_email_findings ? 1 : 0
  name        = "${local.name}-inspector-critical"
  description = "New CRITICAL Inspector findings on ECR images"
  event_pattern = jsonencode({
    source        = ["aws.inspector2"]
    "detail-type" = ["Inspector2 Finding"]
    detail = {
      severity = ["CRITICAL"]
      status   = ["ACTIVE"]
    }
  })
}

resource "aws_cloudwatch_event_target" "inspector_critical" {
  count = var.inspector_email_findings ? 1 : 0
  rule  = aws_cloudwatch_event_rule.inspector_critical[0].name
  arn   = aws_sns_topic.alerts.arn
}
