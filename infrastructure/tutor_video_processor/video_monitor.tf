# New, read-only incident reader. The existing parent IAM roles stay untouched.
data "aws_iam_openid_connect_provider" "video_monitor" {
  url = "https://token.actions.githubusercontent.com"
}

locals {
  # iam-policy-autopilot 0.4.0 generated this unattached API baseline from
  # LMS_v2/.github/ci/video_worker_aws.py. Optional version/tag/legal-hold,
  # Object Lambda and KMS permissions are deliberately excluded: the runtime
  # performs one ordinary AES256-encrypted current-object GET only.
  monitor_api_baseline = jsondecode(file("${path.module}/video_monitor_api_baseline.json"))
  monitor_read_actions = toset(flatten([
    for item in local.monitor_api_baseline.Policies[0].Policy.Statement : [
      for action in item.Action : action if action == "s3:GetObject"
    ] if item.Effect == "Allow"
  ]))
  video_monitor_object = "arn:aws:s3:::lms-staging-files-824892928722/_system/video-worker/status-v1.json"
}

data "aws_iam_policy_document" "video_monitor_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.video_monitor.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:aiteamKBC@223314142/LMS_v2@1339229648:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "video_monitor" {
  name                 = "lms-staging-video-incident-reader"
  assume_role_policy   = data.aws_iam_policy_document.video_monitor_trust.json
  max_session_duration = 3600
  tags = {
    ManagedBy = "Terraform"
    Purpose   = "Sanitized video worker health only"
  }
  lifecycle {
    precondition {
      condition     = terraform.workspace == "london"
      error_message = "Use the existing scoped processor london state, never the missing parent state."
    }
  }
}

resource "aws_iam_role_policy" "video_monitor" {
  name = "sanitized-health-read"
  role = aws_iam_role.video_monitor.id
  policy = jsonencode({
    Version = local.monitor_api_baseline.Policies[0].Policy.Version
    Statement = [{
      Effect   = "Allow"
      Action   = sort(tolist(local.monitor_read_actions))
      Resource = local.video_monitor_object
    }]
  })
  lifecycle {
    precondition {
      condition     = local.monitor_read_actions == toset(["s3:GetObject"])
      error_message = "The generated baseline must provide exactly the selected ordinary object read action."
    }
  }
}

output "video_worker_reader_role_arn" {
  value       = aws_iam_role.video_monitor.arn
  description = "GitHub VIDEO_WORKER_READER_ROLE_ARN; grants no media, database, secrets or deployment access."
}
