# ------------------------------------------------------------
# The S3 bucket that holds this stack's Terraform state (see backend.tf).
#
# It was created once with the AWS CLI (a backend bucket must exist before
# Terraform can use it), then adopted here with import blocks so its settings
# are managed like everything else. Never delete it: it holds the only copy of
# the state and its history.
# ------------------------------------------------------------

locals {
  tfstate_bucket = "lms-staging-tfstate-824892928722"
}

resource "aws_s3_bucket" "tfstate" {
  bucket = local.tfstate_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# HTTPS only
resource "aws_s3_bucket_policy" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.tfstate.arn, "${aws_s3_bucket.tfstate.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

# Keep a year of old state versions; clean up abandoned uploads
resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    id     = "keep-state-history"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 365
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

import {
  to = aws_s3_bucket.tfstate
  id = "lms-staging-tfstate-824892928722"
}
import {
  to = aws_s3_bucket_versioning.tfstate
  id = "lms-staging-tfstate-824892928722"
}
import {
  to = aws_s3_bucket_server_side_encryption_configuration.tfstate
  id = "lms-staging-tfstate-824892928722"
}
import {
  to = aws_s3_bucket_public_access_block.tfstate
  id = "lms-staging-tfstate-824892928722"
}
import {
  to = aws_s3_bucket_ownership_controls.tfstate
  id = "lms-staging-tfstate-824892928722"
}
import {
  to = aws_s3_bucket_policy.tfstate
  id = "lms-staging-tfstate-824892928722"
}
import {
  to = aws_s3_bucket_lifecycle_configuration.tfstate
  id = "lms-staging-tfstate-824892928722"
}
