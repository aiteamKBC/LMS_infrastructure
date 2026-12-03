# ------------------------------------------------------------
# REL09-BP05 / FND04-BP06: a locked copy of the Personal files
# (improvement plan V2, step C4).
#
# New files in the Personal folders of the files bucket are replicated, in
# the same Region, to a separate bucket with S3 Object Lock (governance mode,
# 90 days). A deleted or overwritten file can always be recovered for 90
# days, even by someone with admin rights who deletes all versions in the
# source bucket. Deletes are NOT replicated (delete markers stay in the source).
#
# Storage class GLACIER_IR: ~$0.005/GB-month, millisecond reads, so the copy
# costs about $1/month for ~200 GB. Files that existed before this was
# applied are copied once with S3 Batch Replication (see V2 C4 notes).
# ------------------------------------------------------------

locals {
  # Personal folders (V1 m8/DATA_CLASSIFICATION.md); recordings are excluded
  # (large, and Bunny holds the playback copies)
  locked_copy_prefixes = [
    "kbcdocs/contracts/",
    "kbcdocs/enrolment-docs/",
    "kbcdocs/evidence-approved/",
    "kbcdocs/evidence-quarantine/",
    "kbcdocs/fetch-aptem-evidences/",
    "kbcdocs/feedback-uploads/",
    "kbcdocs/justifications/",
    "kbcdocs/learner-assignments/",
    "kbcdocs/intialassessemnt/",
    "kbcdocs/reviews/",
    "kbcdocs/progress-review-decks/",
    "kbcdocs/outlook-email-attachments/",
  ]
}

resource "aws_s3_bucket" "files_locked" {
  bucket              = "${local.name}-files-locked-${data.aws_caller_identity.current.account_id}"
  object_lock_enabled = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "files_locked" {
  bucket                  = aws_s3_bucket.files_locked.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "files_locked" {
  bucket = aws_s3_bucket.files_locked.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "files_locked" {
  bucket = aws_s3_bucket.files_locked.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_versioning" "files_locked" {
  bucket = aws_s3_bucket.files_locked.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "files_locked" {
  bucket = aws_s3_bucket.files_locked.id
  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = 90
    }
  }
  depends_on = [aws_s3_bucket_versioning.files_locked]
}

# Old versions go after the lock period; current copies stay until the
# retention policy (V2 step D5) says otherwise
resource "aws_s3_bucket_lifecycle_configuration" "files_locked" {
  bucket = aws_s3_bucket.files_locked.id
  rule {
    id     = "old-versions-after-lock"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 120
    }
  }
  depends_on = [aws_s3_bucket_versioning.files_locked]
}

data "aws_iam_policy_document" "files_locked" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.files_locked.arn, "${aws_s3_bucket.files_locked.arn}/*"]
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
}

resource "aws_s3_bucket_policy" "files_locked" {
  bucket     = aws_s3_bucket.files_locked.id
  policy     = data.aws_iam_policy_document.files_locked.json
  depends_on = [aws_s3_bucket_public_access_block.files_locked]
}

# ---- Replication: files bucket -> locked bucket ----
data "aws_iam_policy_document" "s3_replication_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com", "batchoperations.s3.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "files_replication" {
  name               = "${local.name}-files-replication"
  assume_role_policy = data.aws_iam_policy_document.s3_replication_trust.json
}

data "aws_iam_policy_document" "files_replication" {
  statement {
    actions   = ["s3:GetReplicationConfiguration", "s3:ListBucket", "s3:PutInventoryConfiguration"]
    resources = [aws_s3_bucket.files.arn]
  }
  statement {
    actions   = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl", "s3:GetObjectVersionTagging", "s3:GetObjectRetention", "s3:GetObjectLegalHold", "s3:InitiateReplication"]
    resources = ["${aws_s3_bucket.files.arn}/*"]
  }
  statement {
    actions   = ["s3:ReplicateObject", "s3:ReplicateTags", "s3:ObjectOwnerOverrideToBucketOwner"]
    resources = ["${aws_s3_bucket.files_locked.arn}/*"]
  }
  # Batch Replication job report (existing objects, one-off)
  statement {
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/batch-replication/*"]
  }
}

resource "aws_iam_role_policy" "files_replication" {
  name   = "files-replication"
  role   = aws_iam_role.files_replication.id
  policy = data.aws_iam_policy_document.files_replication.json
}

resource "aws_s3_bucket_replication_configuration" "files" {
  bucket = aws_s3_bucket.files.id
  role   = aws_iam_role.files_replication.arn

  dynamic "rule" {
    for_each = local.locked_copy_prefixes
    content {
      id       = "locked-copy-${trimsuffix(replace(rule.value, "kbcdocs/", ""), "/")}"
      priority = rule.key + 1
      status   = "Enabled"

      filter {
        prefix = rule.value
      }

      delete_marker_replication {
        status = "Disabled"
      }

      destination {
        bucket        = aws_s3_bucket.files_locked.arn
        storage_class = "GLACIER_IR"
      }
    }
  }

  depends_on = [aws_s3_bucket_versioning.files, aws_s3_bucket_versioning.files_locked, aws_s3_bucket_object_lock_configuration.files_locked]
}

output "files_locked_bucket" {
  value = aws_s3_bucket.files_locked.id
}
