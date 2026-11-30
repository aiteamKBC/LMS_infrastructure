# Imported baseline revision 6 remains owned here. New processor revisions are
# managed by the separate tutor_video_processor/ root; never manage the same
# revision in both states. IAM, storage and session-worker remain owned here.
# Adopt the existing London tutor-video runtime. Do not apply this change until
# a full plan against the authoritative london state shows imports only.
# The manually registered definitions have NO tags; the bucket/roles have only
# lms:component. A separate provider preserves those live tags without changing
# the default tags of any existing infrastructure resource.
provider "aws" {
  alias               = "tutor_video_live"
  region              = var.aws_region
  allowed_account_ids = ["824892928722"]
}

locals {
  tutor_video_family = "${local.name}-tutor-video"
  tutor_video_tags   = { "lms:component" = "tutor-video" }

  tutor_video_assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*" }
      }
    }]
  })

  # Pinned to the existing revision 6 digest. Advancing this image is a separate
  # reviewed Terraform change, not part of adopting the current runtime.
  tutor_video_image_digest = "sha256:11c16a567806b70ed362648513da1da0e8c948dd92c9dce826e294def9f66dd4"

  tutor_video_environment = {
    CURRICULUM_WARM           = "0"
    DJANGO_ALLOWED_HOSTS      = local.app_environment.DJANGO_ALLOWED_HOSTS
    FRONTEND_URL              = local.app_environment.FRONTEND_URL
    DJANGO_DEBUG              = "false"
    AZURE_MAIL_ENABLED        = "false"
    LOAD_METRIC_ENABLED       = "false"
    COUNTRY_HOLIDAY_AUTO_SYNC = "false"
    ENGLAND_HOLIDAY_AUTO_SYNC = "false"
    OMP_NUM_THREADS           = "2"
    OPENBLAS_NUM_THREADS      = "2"
    TUTOR_VIDEO_CACHE_BUCKET  = aws_s3_bucket.tutor_video_cache.bucket
  }

  # Names only: ECS resolves the values from the existing Secrets Manager JSON.
  # This is revision 6's restricted subset, not every API secret.
  tutor_video_secret_keys = [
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

resource "aws_iam_role" "tutor_video" {
  provider             = aws.tutor_video_live
  for_each             = toset(["execution", "cache", "dispatch"])
  name                 = "${local.tutor_video_family}-${each.key}"
  path                 = "/"
  max_session_duration = 3600
  assume_role_policy   = local.tutor_video_assume_role_policy
  tags                 = local.tutor_video_tags

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = terraform.workspace == "london" && var.aws_region == "eu-west-2" && local.name == "lms-staging"
      error_message = "Tutor-video adoption is restricted to the existing london staging stack in eu-west-2."
    }
  }
}

resource "aws_iam_role_policy" "tutor_video_execution" {
  provider = aws.tutor_video_live
  name     = "processor-execution"
  role     = aws_iam_role.tutor_video["execution"].name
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
        Resource = aws_ecr_repository.backend.arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.api.arn}:log-stream:tutor-video/*"
      },
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = [aws_secretsmanager_secret.app.arn]
      },
    ]
  })
}

resource "aws_iam_role_policy" "tutor_video_cache" {
  provider = aws.tutor_video_live
  name     = "prepared-output-recovery"
  role     = aws_iam_role.tutor_video["cache"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:AbortMultipartUpload", "s3:DeleteObject", "s3:GetObject", "s3:PutObject"]
      Resource = "${aws_s3_bucket.tutor_video_cache.arn}/prepared/*"
    }]
  })
}

# Reuse the exact documents used by the base task role. No copied policy JSON.
resource "aws_iam_role_policy" "tutor_video_app_files" {
  provider = aws.tutor_video_live
  name     = "app-files"
  role     = aws_iam_role.tutor_video["dispatch"].name
  policy   = local.app_files_policy
}

resource "aws_iam_role_policy" "tutor_video_app_permissions" {
  provider = aws.tutor_video_live
  name     = "app-permissions"
  role     = aws_iam_role.tutor_video["dispatch"].name
  policy   = local.app_permissions_policy
}

resource "aws_iam_role_policy" "tutor_video_dispatch" {
  provider = aws.tutor_video_live
  name     = "tutor-video-dispatch"
  role     = aws_iam_role.tutor_video["dispatch"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "ecs:RunTask"
        Resource  = "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task-definition/${local.tutor_video_family}:*"
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn } }
      },
      {
        Effect   = "Allow"
        Action   = "ecs:DescribeTasks"
        Resource = "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task/${aws_ecs_cluster.main.name}/*"
      },
      {
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = [aws_iam_role.tutor_video["execution"].arn, aws_iam_role.tutor_video["cache"].arn]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
    ]
  })
}

# Short-lived prepared outputs for upload recovery. prepared/ is an object-key
# prefix, not a separate bucket or an S3 folder object.
resource "aws_s3_bucket" "tutor_video_cache" {
  provider = aws.tutor_video_live
  bucket   = "${local.tutor_video_family}-cache-${data.aws_caller_identity.current.account_id}"
  tags     = local.tutor_video_tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "tutor_video_cache" {
  provider                = aws.tutor_video_live
  bucket                  = aws_s3_bucket.tutor_video_cache.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "tutor_video_cache" {
  provider = aws.tutor_video_live
  bucket   = aws_s3_bucket.tutor_video_cache.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tutor_video_cache" {
  provider = aws.tutor_video_live
  bucket   = aws_s3_bucket.tutor_video_cache.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled       = false
    blocked_encryption_types = ["SSE-C"]
  }
}

resource "aws_s3_bucket_policy" "tutor_video_cache" {
  provider = aws.tutor_video_live
  bucket   = aws_s3_bucket.tutor_video_cache.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.tutor_video_cache.arn, "${aws_s3_bucket.tutor_video_cache.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

resource "aws_s3_bucket_lifecycle_configuration" "tutor_video_cache" {
  provider                               = aws.tutor_video_live
  bucket                                 = aws_s3_bucket.tutor_video_cache.id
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

# RunTask jobs, not an always-on ECS service. The dispatcher supplies the job
# command at launch; the existing definition deliberately defaults to --help.
resource "aws_ecs_task_definition" "tutor_video" {
  provider                 = aws.tutor_video_live
  family                   = local.tutor_video_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "4096"
  memory                   = "8192"
  execution_role_arn       = aws_iam_role.tutor_video["execution"].arn
  task_role_arn            = aws_iam_role.tutor_video["cache"].arn

  ephemeral_storage {
    size_in_gib = 30
  }
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name              = "worker"
    image             = "${aws_ecr_repository.backend.repository_url}@${local.tutor_video_image_digest}"
    cpu               = 0
    essential         = true
    memoryReservation = 6144
    command           = ["python", "-u", "manage.py", "process_tutor_video", "--help"]
    environment       = [for k, v in local.tutor_video_environment : { name = k, value = v }]
    secrets = [for k in local.tutor_video_secret_keys : {
      name = k, valueFrom = "${aws_secretsmanager_secret.app.arn}:${k}::"
    }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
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

# Declarative imports only. Nothing in this file has been applied.
import {
  to = aws_iam_role.tutor_video["execution"]
  id = "lms-staging-tutor-video-execution"
}
import {
  to = aws_iam_role.tutor_video["cache"]
  id = "lms-staging-tutor-video-cache"
}
import {
  to = aws_iam_role.tutor_video["dispatch"]
  id = "lms-staging-tutor-video-dispatch"
}
import {
  to = aws_iam_role_policy.tutor_video_execution
  id = "lms-staging-tutor-video-execution:processor-execution"
}
import {
  to = aws_iam_role_policy.tutor_video_cache
  id = "lms-staging-tutor-video-cache:prepared-output-recovery"
}
import {
  to = aws_iam_role_policy.tutor_video_app_files
  id = "lms-staging-tutor-video-dispatch:app-files"
}
import {
  to = aws_iam_role_policy.tutor_video_app_permissions
  id = "lms-staging-tutor-video-dispatch:app-permissions"
}
import {
  to = aws_iam_role_policy.tutor_video_dispatch
  id = "lms-staging-tutor-video-dispatch:tutor-video-dispatch"
}
import {
  to = aws_s3_bucket.tutor_video_cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = aws_s3_bucket_public_access_block.tutor_video_cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = aws_s3_bucket_ownership_controls.tutor_video_cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = aws_s3_bucket_server_side_encryption_configuration.tutor_video_cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = aws_s3_bucket_policy.tutor_video_cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = aws_s3_bucket_lifecycle_configuration.tutor_video_cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = aws_ecs_task_definition.tutor_video
  id = "arn:aws:ecs:eu-west-2:824892928722:task-definition/lms-staging-tutor-video:6"
}

# If the existing address is already bound to revision 15/16, Terraform ignores
# this import. prevent_destroy then blocks replacement; see the adoption runbook.
import {
  to = aws_ecs_task_definition.session_worker[0]
  id = "arn:aws:ecs:eu-west-2:824892928722:task-definition/lms-staging-session-worker:17"
}
