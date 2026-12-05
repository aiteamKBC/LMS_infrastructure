# ------------------------------------------------------------
# Request tracing (V2 step H4): OpenTelemetry in the app, an ADOT collector
# next to it in the same task, traces in AWS X-Ray.
# Plan: improvement-plan/V2/H-wa-tool-gaps/TRACING_PLAN.md
#
# For each service in var.otel_services (ECS service names, e.g. "day-api"):
#   - the app gets OTEL_ENABLED=true and starts under opentelemetry-instrument
#     (LMS_v2 backend/docker-entrypoint.sh, branch feat/request-tracing);
#   - an "otel-collector" container is added. It is not essential: if it
#     stops, the app keeps serving (spans are just dropped).
# The task role already allows X-Ray writes (iam.tf, "Tracing").
# Empty list (default) = no change to any task definition.
#
# Turn on for one service at a time, with -target on its task definition
# and service, and watch CPU and p95 for 2 days (TRACING_PLAN.md step 3).
# ------------------------------------------------------------

variable "otel_services" {
  description = "ECS services to trace (e.g. [\"day-api\"]); empty = tracing off everywhere"
  type        = set(string)
  default     = []
}

variable "otel_collector_image" {
  description = "ADOT collector image (pinned version)"
  type        = string
  default     = "public.ecr.aws/aws-observability/aws-otel-collector:v0.51.0"
}

locals {
  otel_collector_config = templatefile("${path.module}/otel-collector.yaml", { region = var.aws_region })

  # Extra app settings per traced service
  otel_app_environment = {
    for s in var.otel_services : s => {
      OTEL_ENABLED                       = "true"
      OTEL_SERVICE_NAME                  = s
      OTEL_RESOURCE_ATTRIBUTES           = "deployment.environment=${var.environment}"
      OTEL_TRACES_EXPORTER               = "otlp"
      OTEL_EXPORTER_OTLP_TRACES_PROTOCOL = "http/protobuf"
      OTEL_EXPORTER_OTLP_TRACES_ENDPOINT = "http://127.0.0.1:4318/v1/traces"
      OTEL_METRICS_EXPORTER              = "none"
      OTEL_LOGS_EXPORTER                 = "none"
      # Every span goes to the collector, which decides what to keep
      OTEL_TRACES_SAMPLER      = "always_on"
      OTEL_PYTHON_ID_GENERATOR = "xray"
      # "none" breaks the Django instrumentation (0.67b1: every request 500s)
      OTEL_PROPAGATORS = "xray"
    }
  }

  # The collector container per traced service
  otel_sidecars = {
    for s in var.otel_services : s => [{
      name              = "otel-collector"
      image             = var.otel_collector_image
      essential         = false
      memoryReservation = 128
      environment       = [{ name = "AOT_CONFIG_CONTENT", value = local.otel_collector_config }]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.api.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "otel-${s}"
        }
      }
    }]
  }
}
