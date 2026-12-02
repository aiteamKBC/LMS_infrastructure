# ------------------------------------------------------------
# OPS-9: owner on every resource (improvement plan, M10 step 42).
# Merged into the providers' default_tags by owner_tags.patch.
# ------------------------------------------------------------

variable "owner" {
  description = "Who answers for these resources (Owner tag on everything Terraform creates)"
  type        = string
  default     = "lms-owner"
}

variable "cost_centre" {
  description = "CostCentre tag, for the monthly cost review (COST-5)"
  type        = string
  default     = "kbc-lms"
}
