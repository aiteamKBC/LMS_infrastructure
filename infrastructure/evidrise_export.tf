# ------------------------------------------------------------
# Evidrise curriculum export (LMS_v2 PRs #887 and #893:
# backend/content_export/). Scoped, read-only, expiring.
#
# Its 6 settings live in two extra versions of the app secret, labelled
# EVIDRISE_EXPORT_20261201 and EVIDRISE_EXPORT_ALL_20261201. They are not in
# AWSCURRENT, so the main secret (secrets.auto.tfvars) is unchanged. They were
# added to login-api and night-api by hand on 1 Dec 2026 (task definitions
# login-api:33, night-api:12); brought into Terraform on 2 Dec so that an apply
# keeps them instead of rolling the two services back.
#
# To change one: put a new secret version with its own label, update the
# version id here, plan, apply. To end the export: empty the map.
# ------------------------------------------------------------

locals {
  evidrise_export_versions = {
    EVIDRISE_EXPORT_ENABLED      = "668e56d6-15b4-4a79-88c2-091561f56769"
    EVIDRISE_EXPORT_EXPIRES_AT   = "668e56d6-15b4-4a79-88c2-091561f56769"
    EVIDRISE_EXPORT_MODULE_IDS   = "668e56d6-15b4-4a79-88c2-091561f56769"
    EVIDRISE_EXPORT_SOURCE_ID    = "668e56d6-15b4-4a79-88c2-091561f56769"
    EVIDRISE_EXPORT_TOKEN_SHA256 = "668e56d6-15b4-4a79-88c2-091561f56769"
    EVIDRISE_EXPORT_ALL_MODULES  = "b69dfe0c-19be-432d-bfdb-9a34776712df"
  }

  evidrise_export_secrets = [
    for k, v in local.evidrise_export_versions :
    { name = k, valueFrom = "${aws_secretsmanager_secret.app.arn}:${k}::${v}" }
  ]

  # night-api serves login at night, so both get it
  evidrise_export_services = ["login_api"]
}
