# ------------------------------------------------------------
# REL-6: request limits in the app (improvement plan, M8 step 32).
# The code is in LMS_v2 (backend/config/request_throttle.py and
# backend/login/security.py); these settings reach every service through
# ecs.tf's app_environment. Changing them restarts the services.
# ------------------------------------------------------------

variable "request_throttle_mode" {
  description = "App request limits: off, log (count and log only) or enforce (answer 429)"
  type        = string
  default     = "log"

  validation {
    condition     = contains(["off", "log", "enforce"], var.request_throttle_mode)
    error_message = "request_throttle_mode must be off, log or enforce."
  }
}

variable "login_throttle_exempt_ips" {
  description = "Comma-separated addresses/networks never limited per IP at sign-in (the college office). Set in a git-ignored tfvars file"
  type        = string
  default     = ""
}

# Only the web services (ecs.tf, night.tf) take requests, so only they get
# these. Kept out of app_environment, which the session worker also uses.
locals {
  request_limit_environment = {
    # The client's address is 2nd from the right in X-Forwarded-For (CloudFront
    # appends the viewer, the load balancer appends CloudFront); entries further
    # left are sent by the client and can be forged.
    TRUSTED_PROXY_HOPS        = "2"
    REQUEST_THROTTLE_MODE     = var.request_throttle_mode
    LOGIN_THROTTLE_EXEMPT_IPS = var.login_throttle_exempt_ips
  }
}
