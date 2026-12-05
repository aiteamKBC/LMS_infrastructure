# ------------------------------------------------------------
# ECR (diagram: "ECR - Docker images") - registry for the backend image
# ------------------------------------------------------------

# Immutable tags (V2 step H7, improvement-plan/V2/H-wa-tool-gaps/SUPPLY_CHAIN.md):
# a pushed image can't be replaced behind its tag. Only the two tags the
# deploy moves stay mutable: var.image_tag ("staging", what the task
# definitions use) and "last-good" (rollback). Turn on only after the app's
# deploy.sh accepts an existing commit tag (branch fix/deploy-immutable-tags),
# or a re-run deploy of the same commit fails at "promote".
variable "ecr_immutable_tags" {
  description = "Make backend image tags immutable, except var.image_tag and last-good"
  type        = bool
  default     = false
}

resource "aws_ecr_repository" "backend" {
  name                 = "${local.name}-backend"
  image_tag_mutability = var.ecr_immutable_tags ? "IMMUTABLE_WITH_EXCLUSION" : "MUTABLE"
  force_delete         = true # staging: allow terraform destroy with images inside

  dynamic "image_tag_mutability_exclusion_filter" {
    for_each = var.ecr_immutable_tags ? [var.image_tag, "last-good"] : []
    content {
      filter      = image_tag_mutability_exclusion_filter.value
      filter_type = "WILDCARD"
    }
  }

  # Free vulnerability scan of every pushed image
  image_scanning_configuration {
    scan_on_push = true
  }
}

# Keep the 20 newest images (each deploy pushes candidate-<commit>-<run> and
# tags it <commit> and, if it goes live, staging and last-good).
# Rules 1-2 shield the live and rollback images: an image matched by a
# higher-priority rule is never expired by a lower one, and these two never
# reach their count. Without them, 20 pushes that never went live (failed
# runs still push a candidate) would delete the last-good image and leave
# rollback with nothing to roll back to. Checked with
# `aws ecr start-lifecycle-policy-preview` on 5 Dec 2026.
resource "aws_ecr_lifecycle_policy" "backend" {
  repository = aws_ecr_repository.backend.name

  policy = jsonencode({
    rules = concat(
      [for i, tag in [var.image_tag, "last-good"] : {
        rulePriority = i + 1
        description  = "Never expire the ${tag} image"
        selection = {
          tagStatus      = "tagged"
          tagPatternList = [tag]
          countType      = "imageCountMoreThan"
          countNumber    = 9999
        }
        action = { type = "expire" }
      }],
      [
        {
          rulePriority = 3
          description  = "Untagged images after 7 days"
          selection = {
            tagStatus   = "untagged"
            countType   = "sinceImagePushed"
            countUnit   = "days"
            countNumber = 7
          }
          action = { type = "expire" }
        },
        {
          rulePriority = 4
          description  = "Keep last 20 images"
          selection = {
            tagStatus   = "any"
            countType   = "imageCountMoreThan"
            countNumber = 20
          }
          action = { type = "expire" }
        },
      ],
    )
  })
}
