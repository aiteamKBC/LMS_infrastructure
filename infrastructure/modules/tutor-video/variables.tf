variable "name" {
  description = "Stack name prefix (e.g. lms-staging); the family becomes <name>-tutor-video"
  type        = string
}

variable "aws_region" {
  description = "Region of the stack (the project's selected Region)"
  type        = string
}

variable "ecs_cluster_arn" {
  description = "ECS cluster the dispatcher may start tasks in"
  type        = string
}

variable "ecs_cluster_name" {
  description = "ECS cluster name (for DescribeTasks permissions)"
  type        = string
}

variable "ecr_repository_url" {
  description = "Backend ECR repository URL (image without tag or digest)"
  type        = string
}

variable "ecr_repository_arn" {
  description = "Backend ECR repository ARN (image pull permission)"
  type        = string
}

variable "baseline_image_digest" {
  description = "Image digest of the adopted baseline revision 6. Advancing it is a separate, reviewed change."
  type        = string
}

variable "log_group_name" {
  description = "CloudWatch log group the processor writes to"
  type        = string
}

variable "log_group_arn" {
  description = "ARN of that log group (log stream permission)"
  type        = string
}

variable "app_secret_arn" {
  description = "ARN of the shared app secret in Secrets Manager (values are never passed here)"
  type        = string
}

variable "django_allowed_hosts" {
  description = "DJANGO_ALLOWED_HOSTS value shared with the API services"
  type        = string
}

variable "frontend_url" {
  description = "FRONTEND_URL value shared with the API services"
  type        = string
}

variable "app_files_policy" {
  description = "JSON of the base task role's app-files policy, reused verbatim on the dispatch role"
  type        = string
}

variable "app_permissions_policy" {
  description = "JSON of the base task role's app-permissions policy, reused verbatim on the dispatch role"
  type        = string
}
