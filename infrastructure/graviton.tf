# ------------------------------------------------------------
# PERF-7 / SUS-5: ARM64 (Graviton) Fargate trial (improvement plan, M10 step 47).
#
# Set a service to "ARM64" only after the image is built for linux/arm64
# (multi-arch build in LMS_v2's deploy-aws.yml, see m10/GRAVITON.md).
# Applying it replaces that service's task definition (rolling restart).
# Graviton Fargate is ~20% cheaper per vCPU-hour and memory-hour.
# ------------------------------------------------------------

variable "service_cpu_architecture" {
  description = "Per-service CPU architecture override (X86_64 or ARM64); services not listed stay X86_64"
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for v in values(var.service_cpu_architecture) : contains(["X86_64", "ARM64"], v)])
    error_message = "Each value must be X86_64 or ARM64."
  }
}
