# ------------------------------------------------------------
# coach-jobs: one small task that runs the coach background jobs
# (LMS_v2 `manage.py run_coach_jobs`):
#   - coaching-recording jobs: Teams calendar, meeting evidence and
#     attendance from Microsoft Graph (4 threads);
#   - the coach Activities snapshot worker.
#
# Before this, every web process started these threads itself: with 8
# workers per task, dozens of threads polled the database every 5 s and made
# ~24,000 Graph calls a day inside day-api, using CPU that requests then
# waited for (60-70% CPU at 0.1 requests per worker, 7 Dec 2026).
# The web services only queue jobs once web_switches.tf sets
# COACH_RECORDINGS_AUTOMATIC and COACH_ACTIVITY_PLAN_WORKER_ENABLED to "false";
# this task picks them up within about 5 seconds.
#
# Cost: 0.5 vCPU / 1 GB, about $0.028/hour (~$20/month), always on.
# The deploy restarts it with the other services (deploy.sh roll).
# ------------------------------------------------------------

resource "aws_ecs_task_definition" "coach_jobs" {
  count = var.coach_jobs_enabled ? 1 : 0

  # Keep the serving revision available until its replacement is registered.
  skip_destroy = var.retain_service_revisions

  lifecycle {
    create_before_destroy = true
  }

  family                   = "${local.name}-coach-jobs"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = var.coach_dedicated_role_enabled ? aws_iam_role.coach_worker[0].arn : aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "worker"
    image     = local.app_image
    essential = true
    command   = ["python", "-u", "manage.py", "run_coach_jobs"]

    environment = [
      for k, v in merge(local.app_environment, {
        WEB_CONCURRENCY = "1"
        # This task is where the jobs run, whatever the web services set
        COACH_RECORDINGS_AUTOMATIC         = "true"
        COACH_ACTIVITY_PLAN_WORKER_ENABLED = "true"
        MIGRATION_REPORT                   = "off"
      }) :
      { name = k, value = v }
    ]

    secrets = concat([
      for k in local.app_secret_keys :
      { name = k, valueFrom = "${aws_secretsmanager_secret.app.arn}:${k}::" }
    ], local.graph_secrets)

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "coach-jobs"
      }
    }

    # Jobs in progress keep their database lease; give them time to finish
    stopTimeout = 60
  }])
}

resource "aws_ecs_service" "coach_jobs" {
  count = var.coach_jobs_enabled ? 1 : 0

  name            = "coach-jobs"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.coach_jobs[0].arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.app[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  # One task only: stop the old one before the new one starts, so two
  # processes never run the jobs at once during a deploy
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  propagate_tags = "SERVICE"

  depends_on = [
    aws_secretsmanager_secret_version.app,
    aws_ecs_cluster_capacity_providers.main,
    aws_iam_role_policy.coach_app,
    aws_iam_role_policy.coach_files,
    aws_iam_role_policy.capacity_sender,
  ]
}
