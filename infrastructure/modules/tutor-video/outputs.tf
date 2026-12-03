output "dispatch_role_arn" {
  description = "Task role for session-worker: lets it start and watch tutor-video tasks"
  value       = aws_iam_role.this["dispatch"].arn
}

output "execution_role_arn" {
  description = "Execution role of the tutor-video tasks (image pull, logs, secrets)"
  value       = aws_iam_role.this["execution"].arn
}

output "cache_role_arn" {
  description = "Task role of the tutor-video tasks (prepared/ cache access)"
  value       = aws_iam_role.this["cache"].arn
}

output "cache_bucket_name" {
  description = "Short-lived prepared-output cache bucket"
  value       = aws_s3_bucket.cache.bucket
}

output "task_definition_family" {
  description = "Task definition family the dispatcher starts"
  value       = local.family
}

output "baseline_task_definition_arn" {
  description = "Adopted baseline revision (6); newer revisions live in tutor_video_processor/"
  value       = aws_ecs_task_definition.baseline.arn
}
