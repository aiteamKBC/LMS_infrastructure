# ------------------------------------------------------------
# Terraform state lives in S3 (moved from the laptop in improvement-plan step 8).
#
# - Encrypted, versioned bucket: every state write is kept as a version, so
#   an old state can be restored from the bucket's version history.
# - use_lockfile: S3 itself holds a lock (<key>.tflock) while a plan or apply
#   runs, so two runs can't write the state at the same time. No DynamoDB table.
# - Workspaces: the "london" workspace is stored at
#   env/london/lms-staging/terraform.tfstate; the old "default" workspace
#   (previous-account Stockholm stack) at lms-staging/terraform.tfstate.
#
# The bucket itself is managed in state_bucket.tf (imported after creation).
# ------------------------------------------------------------

terraform {
  backend "s3" {
    bucket               = "lms-staging-tfstate-824892928722"
    key                  = "lms-staging/terraform.tfstate"
    workspace_key_prefix = "env"
    region               = "eu-west-2"
    encrypt              = true
    use_lockfile         = true
  }
}
