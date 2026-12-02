# ------------------------------------------------------------
# Tutor video processing: one-off ECS tasks (RunTask), not a service.
# session-worker (role "dispatch") starts one task per recording; each task
# runs as "cache" (prepared/ cache access) with "execution" for image pull,
# logs and secrets.
#
# This module owns the 3 roles and their policies, the cache bucket and the
# adopted baseline revision 6. Newer processor revisions (7+) are owned by the
# separate infrastructure/tutor_video_processor/ root and its own state. Never
# manage the same revision in both states.
# ------------------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  family     = "${var.name}-tutor-video"
  tags       = { "lms:component" = "tutor-video" }
  account_id = data.aws_caller_identity.current.account_id

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.aws_region}:${local.account_id}:*" }
      }
    }]
  })

  environment = {
    CURRICULUM_WARM           = "0"
    DJANGO_ALLOWED_HOSTS      = var.django_allowed_hosts
    FRONTEND_URL              = var.frontend_url
    DJANGO_DEBUG              = "false"
    AZURE_MAIL_ENABLED        = "false"
    LOAD_METRIC_ENABLED       = "false"
    COUNTRY_HOLIDAY_AUTO_SYNC = "false"
    ENGLAND_HOLIDAY_AUTO_SYNC = "false"
    OMP_NUM_THREADS           = "2"
    OPENBLAS_NUM_THREADS      = "2"
    TUTOR_VIDEO_CACHE_BUCKET  = aws_s3_bucket.cache.bucket
  }

  # Names only: ECS resolves the values from the existing Secrets Manager JSON.
  # This is revision 6's restricted subset, not every API secret.
  secret_keys = [
    "APP_URL",
    "BUNNY_STREAM_LIBRARY_ID",
    "CLIENTID",
    "DJANGO_SECRET_KEY",
    "Database_url",
    "MICROSOFT_CLIENT_ID",
    "MICROSOFT_CLIENT_SECRET",
    "MICROSOFT_GRAPH_BASE_URL",
    "MICROSOFT_GRAPH_CLIENT_ID",
    "MICROSOFT_GRAPH_CLIENT_SECRET",
    "MICROSOFT_GRAPH_SCOPE",
    "MICROSOFT_GRAPH_TENANT_ID",
    "MICROSOFT_TENANT_ID",
    "TENANTID",
    "BUNNY_LIVE_STREAM_LIBRARY_ID",
    "BUNNY_LIVE_STREAM_API_KEY",
    "BUNNY_LIVE_STREAM_TOKEN_KEY",
  ]
}

# ---------------- IAM ----------------

resource "aws_iam_role" "this" {
  for_each             = toset(["execution", "cache", "dispatch"])
  name                 = "${local.family}-${each.key}"
  path                 = "/"
  max_session_duration = 3600
  assume_role_policy   = local.assume_role_policy
  tags                 = local.tags

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = terraform.workspace == "london" && var.aws_region == "eu-west-2" && var.name == "lms-staging"
      error_message = "Tutor-video adoption is restricted to the existing london staging stack in eu-west-2."
    }
  }
}

resource "aws_iam_role_policy" "execution" {
  name = "processor-execution"
  role = aws_iam_role.this["execution"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:GetDownloadUrlForLayer", "ecr:BatchGetImage"]
        Resource = var.ecr_repository_arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${var.log_group_arn}:log-stream:tutor-video/*"
      },
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = [var.app_secret_arn]
      },
    ]
  })
}

resource "aws_iam_role_policy" "cache" {
  name = "prepared-output-recovery"
  role = aws_iam_role.this["cache"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:AbortMultipartUpload", "s3:DeleteObject", "s3:GetObject", "s3:PutObject"]
      Resource = "${aws_s3_bucket.cache.arn}/prepared/*"
    }]
  })
}

# The dispatch role is session-worker's task role, so it also needs the same
# app permissions as the base task role. Reuse the exact documents, no copies.
resource "aws_iam_role_policy" "app_files" {
  name   = "app-files"
  role   = aws_iam_role.this["dispatch"].name
  policy = var.app_files_policy
}

resource "aws_iam_role_policy" "app_permissions" {
  name   = "app-permissions"
  role   = aws_iam_role.this["dispatch"].name
  policy = var.app_permissions_policy
}

resource "aws_iam_role_policy" "dispatch" {
  name = "tutor-video-dispatch"
  role = aws_iam_role.this["dispatch"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "ecs:RunTask"
        Resource  = "arn:aws:ecs:${var.aws_region}:${local.account_id}:task-definition/${local.family}:*"
        Condition = { ArnEquals = { "ecs:cluster" = var.ecs_cluster_arn } }
      },
      {
        Effect   = "Allow"
        Action   = "ecs:DescribeTasks"
        Resource = "arn:aws:ecs:${var.aws_region}:${local.account_id}:task/${var.ecs_cluster_name}/*"
      },
      {
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = [aws_iam_role.this["execution"].arn, aws_iam_role.this["cache"].arn]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
    ]
  })
}

# ---------------- Cache bucket ----------------
# Short-lived prepared outputs for upload recovery. prepared/ is an object-key
# prefix, not a separate bucket or an S3 folder object.

resource "aws_s3_bucket" "cache" {
  bucket = "${local.family}-cache-${local.account_id}"
  tags   = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "cache" {
  bucket                  = aws_s3_bucket.cache.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "cache" {
  bucket = aws_s3_bucket.cache.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "cache" {
  bucket = aws_s3_bucket.cache.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled       = false
    blocked_encryption_types = ["SSE-C"]
  }
}

resource "aws_s3_bucket_policy" "cache" {
  bucket = aws_s3_bucket.cache.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.cache.arn, "${aws_s3_bucket.cache.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

resource "aws_s3_bucket_lifecycle_configuration" "cache" {
  bucket                                 = aws_s3_bucket.cache.id
  transition_default_minimum_object_size = "all_storage_classes_128K"
  rule {
    id     = "tutor-video-short-recovery"
    status = "Enabled"
    filter {
      prefix = "prepared/"
    }
    expiration {
      days = 1
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# ---------------- Baseline task definition (revision 6) ----------------
# RunTask jobs, not an always-on ECS service. The dispatcher supplies the job
# command at launch; the definition deliberately defaults to --help.

resource "aws_ecs_task_definition" "baseline" {
  family                   = local.family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "4096"
  memory                   = "8192"
  execution_role_arn       = aws_iam_role.this["execution"].arn
  task_role_arn            = aws_iam_role.this["cache"].arn

  ephemeral_storage {
    size_in_gib = 30
  }
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name              = "worker"
    image             = "${var.ecr_repository_url}@${var.baseline_image_digest}"
    cpu               = 0
    essential         = true
    memoryReservation = 6144
    command           = ["python", "-u", "manage.py", "process_tutor_video", "--help"]
    environment       = [for k, v in local.environment : { name = k, value = v }]
    secrets = [for k in local.secret_keys : {
      name = k, valueFrom = "${var.app_secret_arn}:${k}::"
    }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = var.log_group_name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "tutor-video"
      }
    }
    stopTimeout = 120
  }])

  lifecycle {
    prevent_destroy = true
  }
}
