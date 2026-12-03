# The caller passes the provider (the root's aws.tutor_video_live alias), which
# keeps the live tags on these objects without the stack's default tags.
terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}
