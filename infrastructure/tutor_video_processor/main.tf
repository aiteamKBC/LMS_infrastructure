# This root owns only processor revisions created after the imported baseline.
# The parent root continues to own revision 6, IAM, storage and session-worker.
# Never import those existing objects here or reuse the parent's state path.
terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  backend "local" {}
}

provider "aws" {
  region              = "eu-west-2"
  allowed_account_ids = ["824892928722"]
}

# Immutable, read-only source: no latest-family lookup and no ownership overlap
# with the existing infrastructure state, even when that state is unavailable.
data "aws_ecs_task_definition" "baseline" {
  task_definition = "arn:aws:ecs:eu-west-2:824892928722:task-definition/lms-staging-tutor-video:6"
}

data "aws_secretsmanager_secret" "app" {
  name = "lms-staging/app"
}

locals {
  baseline_containers = jsondecode(data.aws_ecs_task_definition.baseline.container_definitions)
  main_library_key = {
    name      = "BUNNY_STREAM_API_KEY"
    valueFrom = "${data.aws_secretsmanager_secret.app.arn}:BUNNY_STREAM_API_KEY::"
  }
  processor_containers = [for container in local.baseline_containers : merge(container, {
    secrets = concat(container.secrets, [local.main_library_key])
  })]
}

resource "aws_ecs_task_definition" "processor" {
  family                   = data.aws_ecs_task_definition.baseline.family
  requires_compatibilities = data.aws_ecs_task_definition.baseline.requires_compatibilities
  network_mode             = data.aws_ecs_task_definition.baseline.network_mode
  cpu                      = data.aws_ecs_task_definition.baseline.cpu
  memory                   = data.aws_ecs_task_definition.baseline.memory
  execution_role_arn       = data.aws_ecs_task_definition.baseline.execution_role_arn
  task_role_arn            = data.aws_ecs_task_definition.baseline.task_role_arn
  container_definitions    = jsonencode(local.processor_containers)

  # Keep prior revisions available for running jobs and rollback.
  skip_destroy = true

  ephemeral_storage {
    size_in_gib = data.aws_ecs_task_definition.baseline.ephemeral_storage[0].size_in_gib
  }
  runtime_platform {
    operating_system_family = data.aws_ecs_task_definition.baseline.runtime_platform[0].operating_system_family
    cpu_architecture        = data.aws_ecs_task_definition.baseline.runtime_platform[0].cpu_architecture
  }

  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = terraform.workspace == "london"
      error_message = "Use this component's london workspace, never the parent infrastructure state."
    }
    precondition {
      condition = (
        data.aws_ecs_task_definition.baseline.cpu == "4096" &&
        data.aws_ecs_task_definition.baseline.memory == "8192" &&
        length(local.baseline_containers) == 1 &&
        local.baseline_containers[0].name == "worker" &&
        !contains([for ref in local.baseline_containers[0].secrets : ref.name], "BUNNY_STREAM_API_KEY")
      )
      error_message = "The expected immutable processor baseline no longer matches this scoped repair."
    }
  }
}

output "task_definition_arn" {
  description = "Versioned processor ARN to activate through the existing tutor policy."
  value       = aws_ecs_task_definition.processor.arn
}
