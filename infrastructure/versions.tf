# ------------------------------------------------------------
# LMS on AWS - Terraform and provider setup
# Region: eu-west-2 (London), next to the Neon databases.
# ------------------------------------------------------------

terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    # Zips the Neon monitor and canary code (external_health.tf)
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }

  # State is in S3 (backend.tf): locked during plan/apply and versioned.
  # The London stack uses the "london" workspace; "default" holds the old
  # Stockholm stack from the previous account (history only).
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
      Owner       = var.owner
      CostCentre  = var.cost_centre
    }
  }
}

# CloudFront only accepts certificates from us-east-1, so the certificate
# is created with this second provider. Nothing else is created there.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
      Owner       = var.owner
      CostCentre  = var.cost_centre
    }
  }
}
