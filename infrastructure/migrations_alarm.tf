# ------------------------------------------------------------
# OPS-3 / OPS05-BP10: tell a person when a release is live but its database
# migrations aren't applied (improvement plan, M5 step 18).
#
# Deploys don't run migrations. Each web container now logs one line at
# start-up (LMS_v2: report_pending_migrations, run from docker-entrypoint.sh):
#   PENDING_MIGRATIONS {"count": N, "migrations": [...]}  or
#   MIGRATIONS_UP_TO_DATE
# This turns PENDING_MIGRATIONS into an alarm email (alerts topic, M3).
# Applying migrations stays a deliberate, reviewed step.
# ------------------------------------------------------------

resource "aws_cloudwatch_log_metric_filter" "pending_migrations" {
  name           = "${local.name}-pending-migrations"
  log_group_name = aws_cloudwatch_log_group.api.name
  pattern        = "\"PENDING_MIGRATIONS\""

  metric_transformation {
    name          = "PendingMigrationsLogged"
    namespace     = "LMS/Deploy"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "pending_migrations" {
  alarm_name          = "${local.name}-pending-migrations"
  alarm_description   = "A web container started with unapplied database migrations. Find the list with Logs Insights: filter @message like /PENDING_MIGRATIONS/. Review and apply them deliberately."
  namespace           = "LMS/Deploy"
  metric_name         = aws_cloudwatch_log_metric_filter.pending_migrations.metric_transformation[0].name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}
