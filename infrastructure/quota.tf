# ------------------------------------------------------------
# REL-7: Fargate vCPU quota (improvement plan, M4 step 17).
#
# The project may run at most 128 Fargate vCPUs (On-Demand). On 1 Dec 2026
# the 14-day peak was 101 vCPUs (79%), while autoscaling maximums allow up
# to ~600, deploys briefly double a service's tasks, and each tutor-video
# job adds 4 vCPUs. At the quota, new tasks fail to start (scale-out,
# deploys and recordings stall).
#
# The increase itself is requested once with the CLI (RUNBOOK step 7); this
# alarm warns before usage gets close to whatever the quota is.
# ------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "fargate_vcpu_quota" {
  alarm_name          = "${local.name}-fargate-vcpu-quota-80pct"
  alarm_description   = "Fargate On-Demand vCPU use above 80% of the quota. New tasks (scale-out, deploys, tutor-video jobs) may fail to start; request a higher quota."
  comparison_operator = "GreaterThanThreshold"
  threshold           = 80
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  metric_query {
    id          = "pct"
    expression  = "100 * usage / SERVICE_QUOTA(usage)"
    label       = "Fargate vCPU % of quota"
    return_data = true
  }
  metric_query {
    id = "usage"
    metric {
      namespace   = "AWS/Usage"
      metric_name = "ResourceCount"
      period      = 300
      stat        = "Maximum"
      dimensions = {
        Service  = "Fargate"
        Type     = "Resource"
        Resource = "vCPU"
        Class    = "Standard/OnDemand"
      }
    }
  }
}
