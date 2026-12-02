# ------------------------------------------------------------
# Entry point for components packaged as modules. The rest of the stack is
# still defined in the per-area files (network.tf, ecs.tf, worker.tf, ...).
# ------------------------------------------------------------

# The tutor-video objects were created by hand with NO default tags (roles and
# bucket only carry lms:component). This provider keeps those live tags without
# changing the default tags of any other resource. worker.tf also uses it for
# session-worker's task definition.
provider "aws" {
  alias               = "tutor_video_live"
  region              = var.aws_region
  allowed_account_ids = ["824892928722"]
}

# ---------------- Tutor video processing ----------------
# Roles, cache bucket and baseline revision 6. Newer processor revisions are
# owned by the separate tutor_video_processor/ root (its own state).
module "tutor_video" {
  source = "./modules/tutor-video"
  providers = {
    aws = aws.tutor_video_live
  }

  name       = local.name
  aws_region = var.aws_region

  ecs_cluster_arn  = aws_ecs_cluster.main.arn
  ecs_cluster_name = aws_ecs_cluster.main.name

  ecr_repository_url = aws_ecr_repository.backend.repository_url
  ecr_repository_arn = aws_ecr_repository.backend.arn
  # Pinned to the existing revision 6 image. Advancing it is a separate,
  # reviewed change, not part of adopting the current runtime.
  baseline_image_digest = "sha256:11c16a567806b70ed362648513da1da0e8c948dd92c9dce826e294def9f66dd4"

  log_group_name = aws_cloudwatch_log_group.api.name
  log_group_arn  = aws_cloudwatch_log_group.api.arn
  app_secret_arn = aws_secretsmanager_secret.app.arn

  django_allowed_hosts = local.app_environment.DJANGO_ALLOWED_HOSTS
  frontend_url         = local.app_environment.FRONTEND_URL

  app_files_policy       = local.app_files_policy
  app_permissions_policy = local.app_permissions_policy
}

# ---------------- Adoption of existing objects ----------------
# Declarative imports (allowed only in the root module, but they can target
# module addresses). Once applied, these blocks are no-ops and can be removed.
import {
  to = module.tutor_video.aws_iam_role.this["execution"]
  id = "lms-staging-tutor-video-execution"
}
import {
  to = module.tutor_video.aws_iam_role.this["cache"]
  id = "lms-staging-tutor-video-cache"
}
import {
  to = module.tutor_video.aws_iam_role.this["dispatch"]
  id = "lms-staging-tutor-video-dispatch"
}
import {
  to = module.tutor_video.aws_iam_role_policy.execution
  id = "lms-staging-tutor-video-execution:processor-execution"
}
import {
  to = module.tutor_video.aws_iam_role_policy.cache
  id = "lms-staging-tutor-video-cache:prepared-output-recovery"
}
import {
  to = module.tutor_video.aws_iam_role_policy.app_files
  id = "lms-staging-tutor-video-dispatch:app-files"
}
import {
  to = module.tutor_video.aws_iam_role_policy.app_permissions
  id = "lms-staging-tutor-video-dispatch:app-permissions"
}
import {
  to = module.tutor_video.aws_iam_role_policy.dispatch
  id = "lms-staging-tutor-video-dispatch:tutor-video-dispatch"
}
import {
  to = module.tutor_video.aws_s3_bucket.cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = module.tutor_video.aws_s3_bucket_public_access_block.cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = module.tutor_video.aws_s3_bucket_ownership_controls.cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = module.tutor_video.aws_s3_bucket_server_side_encryption_configuration.cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = module.tutor_video.aws_s3_bucket_policy.cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = module.tutor_video.aws_s3_bucket_lifecycle_configuration.cache
  id = "lms-staging-tutor-video-cache-824892928722"
}
import {
  to = module.tutor_video.aws_ecs_task_definition.baseline
  id = "arn:aws:ecs:eu-west-2:824892928722:task-definition/lms-staging-tutor-video:6"
}

# session-worker's live revision 17 (its role is the module's dispatch role).
import {
  to = aws_ecs_task_definition.session_worker[0]
  id = "arn:aws:ecs:eu-west-2:824892928722:task-definition/lms-staging-session-worker:17"
}
