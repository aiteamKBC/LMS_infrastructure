# ------------------------------------------------------------
# Session results worker: Teams recordings, attendance and transcripts
# (SharePoint/Graph -> Bunny), run in the background instead of on web
# requests. One task, no load balancer, same backend image and settings as
# the API services.
#
# The opt-in notification scheduler runs as PID 1 and handles SIGTERM.
# By default it runs `manage.py process_session_results --scheduled --limit 10` in a
# loop: one batch, then a pause of session_worker_pause_seconds, forever.
# A failed batch (jobs needing retry) doesn't stop the loop; if the task
# itself stops, ECS starts a new one.
#
# Deploys: the pipeline restarts every service in the cluster, so this worker
# moves to each new backend image together with the APIs.
# Only ONE place may run this: the web services keep SESSION_RESULTS_AUTOMATIC
# off (ecs.tf), and the VPS's own scheduler/timer must be stopped.
# ------------------------------------------------------------

variable "session_worker_enabled" {
  description = "Run the session results worker (Teams recordings to Bunny)"
  type        = bool
  default     = true
}

variable "session_worker_pause_seconds" {
  description = "Pause between the end of one batch and the start of the next"
  type        = number
  default     = 60
}

variable "session_review_seconds" {
  description = "How often the worker runs review_session_recordings (the app reviews in 5-minute slots)"
  type        = number
  default     = 300
}

variable "session_worker_cpu" {
  description = "Recording worker CPU units; 1024 restores the previous allocation"
  type        = number
  default     = 512
  validation {
    condition     = contains([512, 1024], var.session_worker_cpu)
    error_message = "Use 512 or 1024 CPU units for the recording worker."
  }
}

variable "session_worker_memory" {
  description = "Recording worker memory in MiB; 3072 restores the previous allocation"
  type        = number
  default     = 1024
  validation {
    condition     = contains([1024, 2048, 3072], var.session_worker_memory)
    error_message = "Use 1024, 2048 or 3072 MiB for the recording worker."
  }
}

locals {
  worker_name = "session-worker"

  # Revision 17 references, names only. Keep these independent of local API
  # secret inputs; all values still come from the existing Secrets Manager JSON.
  session_worker_secret_keys = [
    "ALLOW_PRODUCTION_MOCK_MODE",
    "APPLE_CALDAV_SERVER",
    "APP_URL",
    "APTEMAUTOEXTRACTINGDATABASE",
    "APTEM_AUTO_REFRESH_COOKIE",
    "APTEM_COOKIE_HEADER",
    "APTEM_DOWNLOAD_DIRECTORY",
    "APTEM_LOGIN_EMAIL",
    "APTEM_LOGIN_PASSWORD",
    "APTEM_MAX_BATCH_SIZE",
    "APTEM_MAX_RETRIES",
    "APTEM_MIN_WORD_COUNT",
    "APTEM_REQUEST_DELAY_SECONDS",
    "APTEM_REQUEST_TIMEOUT_SECONDS",
    "ASSISTANT_CONVERSATIONS_DATABASE_URL",
    "AUDIT_DATABASE_URL",
    "AWS_S3_STORAGE_ENDPOINT_URL",
    "AZURE_APPROVED_CONTAINER",
    "AZURE_EMAIL",
    "AZURE_LOGIN_APP",
    "AZURE_LOGIN_APP_CLIENT_ID",
    "AZURE_LOGIN_APP_CLIENT_SECRET",
    "AZURE_LOGIN_APP_TENANT_ID",
    "AZURE_QUARANTINE_CONTAINER",
    "AZURE_REJECTED_CONTAINER",
    "AZURE_SAS_TTL_MINUTES",
    "AZURE_STORAGE_ACCOUNT",
    "AZURE_STORAGE_CONNECTION_STRING",
    "AZURE_STORAGE_KEY",
    "BREATHE_API_KEY_DEMO",
    "BREATHE_API_KEY_PRODUCTION",
    "BUNNY_STREAM_API_KEY",
    "BUNNY_STREAM_ENABLED",
    "BUNNY_STREAM_LIBRARY_ID",
    "BUNNY_STREAM_TOKEN_KEY",
    "CACHE_DEFAULT_TIMEOUT",
    "CALENDARIFIC_API_KEY",
    "CALENDAR_REQUEST_TIMEOUT_MS",
    "CLIENTID",
    "COACHING_SESSIONS_DATABASE_URL",
    "CREDENTIAL_ENCRYPTION_KEY",
    "DJANGO_CSRF_TRUSTED_ORIGINS",
    "DJANGO_SECRET_KEY",
    "Database_url",
    "Drive_account",
    "FREE_COURSE_AUTHORING_WRITE_MODE",
    "GEOIP_DATABASE_PATH",
    "GOOGLE_CLIENT_ID",
    "GOOGLE_CLIENT_SECRET",
    "ICS_MAX_FILE_SIZE_BYTES",
    "INCLUSION_SSO_CALLBACK_URL",
    "INCLUSION_SSO_SECRET",
    "KBCDATABASE",
    "KBC_LMS_API_KEY",
    "KBC_LMS_GOOGLE_CLIENT_ID",
    "KBC_LMS_GOOGLE_CLIENT_SECRET",
    "KBC_LMS_YOUTUBE_API_KEY",
    "LASR-ADUTIOD-CLNE",
    "LIVEKIT_API_KEY",
    "LIVEKIT_API_SECRET",
    "LIVEKIT_URL",
    "MAX_AVAILABILITY_RANGE_DAYS",
    "MCP_COMPONENT_CREATION_ENABLED",
    "MCP_CONTENT_EDITING_ENABLED",
    "MCP_ENABLED",
    "MCP_FILE_UPLOADS_ENABLED",
    "MCP_PUBLIC_BASE_URL",
    "MCP_QUIZ_CREATION_ENABLED",
    "MCP_STRUCTURE_CREATION_ENABLED",
    "MCP_VIDEO_UPLOADS_ENABLED",
    "MICROSOFT_CLIENT_ID",
    "MICROSOFT_CLIENT_SECRET",
    "MICROSOFT_GRAPH_BASE_URL",
    "MICROSOFT_GRAPH_CLIENT_ID",
    "MICROSOFT_GRAPH_CLIENT_SECRET",
    "MICROSOFT_GRAPH_SCOPE",
    "MICROSOFT_GRAPH_TENANT_ID",
    "MICROSOFT_SSO_CLIENT_ID",
    "MICROSOFT_SSO_CLIENT_SECRET",
    "MICROSOFT_SSO_TENANT_ID",
    "MICROSOFT_TENANT",
    "MICROSOFT_TENANT_ID",
    "MOCK_CALENDAR_MODE",
    "NEW_ENDPOINT_URL",
    "OLD_OTJH_ENABLED",
    "OPENAI_API_KEY",
    "OPENAI_MODEL",
    "OPENAI_MODERATION_MODEL",
    "OPENAI_REFLECTION_MODEL",
    "OPENAI_TRANSCRIPTION_MODEL",
    "SAFEGUARDING_SSO_CALLBACK_URL",
    "SAFEGUARDING_SSO_SECRET",
    "SECURE_HSTS_SECONDS",
    "SESSION_SECRET",
    "SPOTIFY_CLIENT_ID",
    "SPOTIFY_CLIENT_SECRET",
    "SafeGuarding_database_url",
    "TENANTID",
    "TRUST_PROXY_IP_HEADER",
    "YOUTUBE_COOKIES_B64",
    "security_Database_url",
    "BUNNY_LIVE_STREAM_LIBRARY_ID",
    "BUNNY_LIVE_STREAM_API_KEY",
    "BUNNY_LIVE_STREAM_TOKEN_KEY",
    "BUNNY_COACH_STREAM_LIBRARY_ID",
    "BUNNY_COACH_STREAM_API_KEY",
    "BUNNY_COACH_STREAM_TOKEN_KEY",
    "BUNNY_LIVE_RECORDING_UPLOADS_ENABLED",
    "BUNNY_RECORDING_DIRECT_FETCH_ENABLED",
    "BUNNY_COACH_RECORDING_UPLOADS_ENABLED",
    "BUNNY_SESSION_ATTACHMENTS_ZONE",
    "BUNNY_SESSION_ATTACHMENTS_KEY",
    "BUNNY_SESSION_ATTACHMENTS_HOST",
  ]

  # sh is PID 1: on stop, ECS sends it SIGTERM; the current batch finishes
  # (up to stopTimeout) and the loop then exits instead of starting another
  #
  # Every session_review_seconds it also runs review_session_recordings (a
  # small slice of saved recordings, HEAD only; confirmed missing files are
  # queued for this same worker). The web services' built-in reviewer thread
  # is off with SESSION_RESULTS_AUTOMATIC, so this loop is its scheduler.
  # Never --full here: that is an operator audit that queues every gap.
  session_worker_command = join(" ", [
    "stop=0; last_review=0; trap 'stop=1' TERM INT;",
    "while [ \"$stop\" = 0 ]; do",
    "python -u manage.py process_session_results --scheduled --limit 10",
    "|| echo \"session worker: batch exited with status $? (jobs needing retry are retried later)\";",
    "[ \"$stop\" = 0 ] || break;",
    "now=$(date +%s);",
    "if [ $((now - last_review)) -ge ${var.session_review_seconds} ]; then",
    "last_review=$now;",
    "python -u manage.py review_session_recordings",
    "|| echo \"session worker: recording review exited with status $? (retried next pass)\";",
    "fi;",
    "[ \"$stop\" = 0 ] || break;",
    "sleep ${var.session_worker_pause_seconds} & wait $!;",
    "done; echo 'session worker: stopped'",
  ])
}

resource "aws_ecs_task_definition" "session_worker" {
  provider = aws.tutor_video_live
  count    = var.session_worker_enabled ? 1 : 0

  family                   = "${local.name}-${local.worker_name}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.session_worker_cpu
  memory                   = var.session_worker_memory
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = module.tutor_video.dispatch_role_arn

  # A change registers a new revision and keeps the old one registered
  # (skip_destroy), so the revision adopted from the live tutor-video runtime
  # is never deregistered. This replaced prevent_destroy (V2 step D1), which
  # blocked every change, including the shared app_environment.
  skip_destroy = true

  lifecycle {
    precondition {
      condition     = terraform.workspace == "london" && var.aws_region == "eu-west-2" && local.name == "lms-staging"
      error_message = "Tutor-video adoption is restricted to the existing london staging stack in eu-west-2."
    }
    precondition {
      condition     = var.session_worker_cpu != 1024 || var.session_worker_memory >= 2048
      error_message = "A 1024 CPU Fargate task requires at least 2048 MiB."
    }
    precondition {
      condition     = local.call_configuration_valid
      error_message = "Encrypted calls require pilot or notification mode and a pinned Graph version or both certificate keys."
    }
  }

  # Recordings that go to Azure are streamed through a temporary file
  ephemeral_storage {
    size_in_gib = 50
  }

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "worker"
    image     = local.app_image
    essential = true
    command   = local.session_command

    # Preserve revision 17's marker and references independently of API secret
    # inputs. Changing app_secrets locally must not replace this definition.
    environment = [for k, v in merge(local.app_environment, {
      WEB_CONCURRENCY              = "1"
      APP_SECRETS_VERSION          = var.worker_call_events_enabled && local.graph_version == "" ? tostring(var.app_secrets_version) : "1754677119"
      TUTOR_VIDEO_DISPATCH_ENABLED = "true"
    }) : { name = k, value = v }]
    secrets = concat([
      for k in local.session_worker_secret_keys :
      { name = k, valueFrom = "${aws_secretsmanager_secret.app.arn}:${k}::" }
    ], local.graph_secrets)

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = local.worker_name
      }
    }

    # Time for the current batch to finish when ECS stops the task (Fargate maximum)
    stopTimeout = 120
  }])
}

resource "aws_ecs_service" "session_worker" {
  count = var.session_worker_enabled ? 1 : 0

  name            = local.worker_name
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.session_worker[0].arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.app[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  # Never two workers: stop the old one before starting the new one on a
  # deploy (jobs are leased in the database, so a short gap is harmless)
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  propagate_tags = "SERVICE"

  depends_on = [aws_secretsmanager_secret_version.app, aws_ecs_cluster_capacity_providers.main]
}
