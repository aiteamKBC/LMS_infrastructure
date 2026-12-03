# Mock provider only: fake state in memory, no AWS credentials or live state.
# New-secret version reads are deferred until apply; simulate that phase only
# through mock AWS, never a normal terraform apply against the real provider.
mock_provider "aws" {
  mock_data "aws_ecs_task_definition" {
    defaults = {
      family                   = "fixture-tutor-video"
      cpu                      = "4096"
      memory                   = "8192"
      network_mode             = "awsvpc"
      requires_compatibilities = ["FARGATE"]
      execution_role_arn       = "arn:aws:iam::824892928722:role/fixture"
      task_role_arn            = "arn:aws:iam::824892928722:role/fixture"
      ephemeral_storage        = [{ size_in_gib = 30 }]
      runtime_platform         = [{ operating_system_family = "LINUX", cpu_architecture = "X86_64" }]
      container_definitions = jsonencode([{
        name        = "worker", image = "example.invalid/image@sha256:0000000000000000000000000000000000000000000000000000000000000000"
        environment = [], secrets = []
      }])
    }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:eu-west-2:824892928722:secret:fixture-AbCdEf" }
  }
  mock_data "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::824892928722:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_secretsmanager_secret_versions" {
    defaults = {
      secret_arn = "arn:aws:secretsmanager:eu-west-2:824892928722:secret:lms-staging/video-monitor-github-app-AbCdEf"
      versions   = [{ version_id = "fixture-version", version_stages = ["AWSCURRENT"], created_time = "", last_accessed_date = "" }]
    }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::824892928722:role/fixture" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:eu-west-2:824892928722:function:fixture" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:eu-west-2:824892928722:secret:lms-staging/video-monitor-github-app-AbCdEf" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-west-2:824892928722:fixture" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-2:824892928722:log-group:fixture" }
  }
  mock_resource "aws_scheduler_schedule_group" {
    defaults = { arn = "arn:aws:scheduler:eu-west-2:824892928722:schedule-group/fixture" }
  }
}

override_data {
  target = data.aws_secretsmanager_secret_versions.video_monitor_clock[0]
  values = {
    secret_arn = "arn:aws:secretsmanager:eu-west-2:824892928722:secret:lms-staging/video-monitor-github-app-AbCdEf"
    versions   = [{ version_id = "fixture-version", version_stages = ["AWSCURRENT"], created_time = "", last_accessed_date = "" }]
  }
}

run "explicit_disable_creates_no_clock_or_key" {
  command = plan
  variables {
    video_monitor_clock_enabled            = false
    video_monitor_clock_key_secret_enabled = false
  }
  assert {
    condition     = length(aws_lambda_function.video_monitor_clock) == 0 && length(aws_secretsmanager_secret.video_monitor_clock) == 0
    error_message = "Explicit disable must create no clock or private-key metadata."
  }
}

run "bootstrap_creates_key_metadata_without_running_a_clock" {
  command = plan
  variables {
    video_monitor_clock_enabled            = false
    video_monitor_clock_key_secret_enabled = true
  }
  assert {
    condition     = length(aws_secretsmanager_secret.video_monitor_clock) == 1 && length(aws_lambda_function.video_monitor_clock) == 0 && length(aws_scheduler_schedule.video_monitor_clock) == 0
    error_message = "Key bootstrap must not activate a timer or Lambda."
  }
}

run "enable_clock_with_current_key_metadata" {
  command = apply
  variables {
    video_monitor_clock_enabled         = true
    video_monitor_clock_app_id          = "12345"
    video_monitor_clock_installation_id = "45678"
  }
  assert {
    condition     = length(aws_scheduler_schedule.video_monitor_clock) == 1 && aws_lambda_function.video_monitor_clock[0].environment[0].variables.GITHUB_APP_KEY_SECRET_ARN == data.aws_secretsmanager_secret_versions.video_monitor_clock[0].secret_arn
    error_message = "Activation must use the dedicated metadata-verified key."
  }
}

run "default_london_activation_uses_verified_installation" {
  command = plan
  assert {
    condition = (length(aws_lambda_function.video_monitor_clock) == 1 &&
      length(aws_secretsmanager_secret.video_monitor_clock) == 1 &&
      aws_lambda_function.video_monitor_clock[0].environment[0].variables.GITHUB_APP_ID == "Iv23liQDWlqNmGwrjtfH" &&
    aws_lambda_function.video_monitor_clock[0].environment[0].variables.GITHUB_INSTALLATION_ID == "188566151")
    error_message = "The London activation must select the verified dedicated App and installation."
  }
}

run "scheduler_context_token_remains_literal_in_wire_json" {
  command = plan
  assert {
    condition = (strcontains(aws_scheduler_schedule.video_monitor_clock[0].target[0].input, "<aws.scheduler.scheduled-time>") &&
      !strcontains(aws_scheduler_schedule.video_monitor_clock[0].target[0].input, "\\u003c") &&
    jsondecode(aws_scheduler_schedule.video_monitor_clock[0].target[0].input).scheduled_time == "<aws.scheduler.scheduled-time>")
    error_message = "Scheduler must see the literal context token, not JSON-escaped angle brackets."
  }
}

run "reject_activation_without_current_key_version" {
  command = plan
  variables {
    video_monitor_clock_enabled         = true
    video_monitor_clock_app_id          = "12345"
    video_monitor_clock_installation_id = "45678"
  }
  override_data {
    target = data.aws_secretsmanager_secret_versions.video_monitor_clock[0]
    values = { versions = [], secret_arn = "arn:aws:secretsmanager:eu-west-2:824892928722:secret:lms-staging/video-monitor-github-app-AbCdEf" }
  }
  expect_failures = [data.aws_secretsmanager_secret_versions.video_monitor_clock]
}
