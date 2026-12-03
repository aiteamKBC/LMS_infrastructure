# ------------------------------------------------------------
# SEC-3: keep an audit trail (improvement plan, M3 step 13).
#
# One private log bucket for:
#   cloudtrail/  every AWS API call (who changed what), kept 1 year
#   alb/         load balancer access logs, kept 90 days
#   cloudfront/  CloudFront access logs, kept 90 days
#   config/      AWS Config history (detection.tf), kept 1 year
#
# ALB and CloudFront logging are switched on by the small edits in
# alb.patch and cloudfront.patch (they change existing resources).
# ------------------------------------------------------------

data "aws_caller_identity" "audit" {}

locals {
  logs_bucket = "${local.name}-logs-${data.aws_caller_identity.audit.account_id}"
  trail_name  = "${local.name}-trail"
  trail_arn   = "arn:aws:cloudtrail:${var.aws_region}:${data.aws_caller_identity.audit.account_id}:trail/${local.name}-trail"

  # Elastic Load Balancing's log-delivery account for eu-west-2 (London)
  elb_log_account = "652711504416"
}

resource "aws_s3_bucket" "logs" {
  bucket = local.logs_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# CloudFront standard logs are written with an ACL grant, so ACLs must be
# allowed (BucketOwnerPreferred); the bucket still owns every object
resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

# Load balancer logs require SSE-S3 (not KMS)
resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    id     = "cloudtrail-1-year"
    status = "Enabled"
    filter {
      prefix = "cloudtrail/"
    }
    expiration {
      days = 365
    }
  }
  rule {
    id     = "config-1-year"
    status = "Enabled"
    filter {
      prefix = "config/"
    }
    expiration {
      days = 365
    }
  }
  rule {
    id     = "alb-90-days"
    status = "Enabled"
    filter {
      prefix = "alb/"
    }
    expiration {
      days = 90
    }
  }
  rule {
    id     = "cloudfront-90-days"
    status = "Enabled"
    filter {
      prefix = "cloudfront/"
    }
    expiration {
      days = 90
    }
  }
  rule {
    id     = "canary-30-days"
    status = "Enabled"
    filter {
      prefix = "canary/"
    }
    expiration {
      days = 30
    }
  }
}

data "aws_iam_policy_document" "logs_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.logs.arn, "${aws_s3_bucket.logs.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # CloudTrail: only this account's trail may write
  statement {
    sid       = "CloudTrailAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.logs.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "CloudTrailWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/cloudtrail/AWSLogs/${data.aws_caller_identity.audit.account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }

  # Load balancer access logs (London's ELB log-delivery account)
  statement {
    sid       = "AlbAccessLogs"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/alb/AWSLogs/${data.aws_caller_identity.audit.account_id}/*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.elb_log_account}:root"]
    }
  }

  # AWS Config history (detection.tf)
  statement {
    sid       = "ConfigAclCheck"
    actions   = ["s3:GetBucketAcl", "s3:ListBucket"]
    resources = [aws_s3_bucket.logs.arn]
    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.audit.account_id]
    }
  }
  statement {
    sid       = "ConfigWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/config/AWSLogs/${data.aws_caller_identity.audit.account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.audit.account_id]
    }
  }
}

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id
  policy = data.aws_iam_policy_document.logs_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.logs]
}

# Every management API call, all Regions (IAM and other global events
# included), with tamper-evident digest files
resource "aws_cloudtrail" "main" {
  name                          = local.trail_name
  s3_bucket_name                = aws_s3_bucket.logs.id
  s3_key_prefix                 = "cloudtrail"
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  depends_on = [aws_s3_bucket_policy.logs]
}
