# ------------------------------------------------------------
# Monthly AWS cost budget (V2 step H2, cost governance).
#
# Created in the console in Nov 2026 at $2,300 and brought into Terraform
# on 5 Dec 2026 (terraform import, id "<account id>:lms-monthly-cost").
# It covers AWS only; Neon is billed separately and is in the monthly cost
# report.
#
# Level, before VAT (tax is left out, as in the cost reports; AWS books the
# month's VAT estimate as one line, e.g. $463 on 3 Nov 2026, which would
# trip the alerts on its own): a normal month is about $960 (Dec 2026:
# ~$30 a day, plus about $30 of monthly charges on the 1st). $1,300 keeps
# the 80% email (~$1,040) quiet in a normal month, while a peak like
# 19-20 Nov 2026 (~$700 of AWS in two days) trips the forecast email.
# Review it with the monthly report.
#
# Emails go to var.alert_email (alerts.auto.tfvars, git-ignored), the same
# address as the CloudWatch alarms. AWS Budgets only alerts; it never stops
# anything. A spend limit (AWS Settings > Billing) is a separate decision,
# recorded in DECISIONS.md.
# ------------------------------------------------------------

variable "monthly_budget_usd" {
  description = "Monthly AWS cost budget in USD (alerts at 80% actual, 100% actual and 100% forecast)"
  type        = number
  default     = 1300
}

resource "aws_budgets_budget" "monthly" {
  name              = "lms-monthly-cost"
  budget_type       = "COST"
  limit_amount      = format("%.1f", var.monthly_budget_usd)
  limit_unit        = "USD"
  time_unit         = "MONTHLY"
  time_period_start = "2026-11-01_00:00"

  cost_types {
    include_tax = false
  }

  dynamic "notification" {
    for_each = [
      { type = "ACTUAL", threshold = 80 },
      { type = "ACTUAL", threshold = 100 },
      { type = "FORECASTED", threshold = 100 },
    ]
    content {
      comparison_operator        = "GREATER_THAN"
      notification_type          = notification.value.type
      threshold                  = notification.value.threshold
      threshold_type             = "PERCENTAGE"
      subscriber_email_addresses = var.alert_email != "" ? [var.alert_email] : []
    }
  }
}
