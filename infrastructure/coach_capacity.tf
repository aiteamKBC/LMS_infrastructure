# Shared with the coach task declaration. Changing identity and authorising
# automatic parking are separate rollouts so the worker can be exercised warm.
variable "coach_jobs_enabled" {
  description = "Run the coach background jobs in their own task (coach-jobs)"
  type        = bool
  default     = true
}

variable "coach_dedicated_role_enabled" {
  description = "Run coach-jobs with an isolated ECS task role before enabling any coach capacity controller."
  type        = bool
  default     = false
  nullable    = false
}

resource "aws_iam_role" "coach_worker" {
  count              = var.coach_dedicated_role_enabled ? 1 : 0
  name               = local.worker_role_names.coach
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json

  lifecycle {
    precondition {
      condition     = var.coach_jobs_enabled
      error_message = "A dedicated coach role requires the existing coach-jobs service."
    }
  }
}

# Reuse only the existing application policies. Task execution, web and
# session dispatch retain their own roles and never inherit coach parking.
resource "aws_iam_role_policy" "coach_app" {
  count  = length(aws_iam_role.coach_worker)
  name   = "app-permissions"
  role   = aws_iam_role.coach_worker[0].name
  policy = local.app_permissions_policy
}

resource "aws_iam_role_policy" "coach_files" {
  count  = length(aws_iam_role.coach_worker)
  name   = "app-files"
  role   = aws_iam_role.coach_worker[0].name
  policy = local.app_files_policy
}
