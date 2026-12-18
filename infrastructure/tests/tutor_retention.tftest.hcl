mock_provider "aws" {}
mock_provider "aws" {
  alias = "us_east_1"
}
mock_provider "archive" {}

run "preserve_exact_processor_tags_before_expiry" {
  command = plan
  plan_options {
    target = [aws_ecr_lifecycle_policy.backend]
  }
  assert {
    condition = alltrue([
      for i, tag in [var.image_tag, "last-good", local.tutor_pins.active, local.tutor_pins.rollback] :
      jsondecode(aws_ecr_lifecycle_policy.backend.policy).rules[i].selection.tagPatternList == [tag]
      && jsondecode(aws_ecr_lifecycle_policy.backend.policy).rules[i].selection.countNumber == 9999
      && jsondecode(aws_ecr_lifecycle_policy.backend.policy).rules[i].rulePriority == i + 1
    ])
    error_message = "Each live and rollback tag must be independently protected."
  }
  assert {
    condition = (
      jsondecode(aws_ecr_lifecycle_policy.backend.policy).rules[4].selection.tagStatus == "untagged" &&
      jsondecode(aws_ecr_lifecycle_policy.backend.policy).rules[5].selection.tagStatus == "any" &&
      jsondecode(aws_ecr_lifecycle_policy.backend.policy).rules[5].selection.countNumber == 20
    )
    error_message = "Keep both bounded cleanup rules after the four protected tags."
  }
}
