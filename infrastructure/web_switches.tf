# ------------------------------------------------------------
# REL-8: emergency switches for the web services (improvement plan, M9 step 41).
# See improvement-plan/m9/DEPENDENCIES.md, part 3.
#
# Background work that the app starts inside the web processes. Today these
# settings are not set anywhere, so the code default ("true") applies. Listing
# them here with the same values changes nothing in the app; it only turns
# each one into a one-line edit + apply when it must be switched off.
#
# Why not ecs.tf's app_environment: the session worker uses app_environment
# too, and its task definition has prevent_destroy. Any change there makes
# `terraform plan` fail with "Instance cannot be destroyed" (tested 2 Dec).
# Only the web services (ecs.tf, night.tf) get these.
#
# Changing a value restarts all 7 API services and night-api (rolling restart;
# tasks are replaced one by one). The session worker is not touched.
# ------------------------------------------------------------

# London already disables this schedule on every web task. A null input
# represents a legacy definition during state-only adoption of rollback guards.
variable "web_coach_effectiveness_email_schedule" {
  type    = bool
  default = false
}

variable "retain_service_revisions" {
  type        = bool
  default     = false
  nullable    = false
  description = "Preserve superseded web and coach task definitions during a coordinated rollout. Enable on the preceding revisions first."
}

locals {
  web_switches = merge({
    # 4 background threads per web process (calendar, evidence x2, attendance)
    # that run coaching-recording jobs; they start when a request queues a job.
    # "false" since 8 Dec 2026: the coach-jobs task (coach_jobs.tf) runs them.
    COACH_RECORDINGS_AUTOMATIC = "false"

    # Coach Activities snapshot worker thread in each web process (same move
    # to coach-jobs; needs LMS_v2 with the COACH_ACTIVITY_PLAN_WORKER_ENABLED setting)
    COACH_ACTIVITY_PLAN_WORKER_ENABLED = "false"

    # 30-second loop per web process that creates quality tickets for
    # feedback responses (starts on the first /engagement_api/feedback/ request)
    FEEDBACK_QUALITY_TICKET_WORKER = "true"

    # Daily GOV.UK bank-holiday download in each web process
    ENGLAND_HOLIDAY_AUTO_SYNC = "true"

    # Curriculum cache warm-up after each start and after curriculum edits
    # (curriculum-api and night-api web processes)
    CURRICULUM_WARM = "true"

    # Queue a background coach-dashboard rebuild after coaching data changes
    COACH_DASHBOARD_BACKGROUND_REFRESH_ENABLED = "true"
    }, var.web_coach_effectiveness_email_schedule == null ? {} : {
    COACH_EFFECTIVENESS_EMAIL_SCHEDULE = tostring(var.web_coach_effectiveness_email_schedule)
  })
}
