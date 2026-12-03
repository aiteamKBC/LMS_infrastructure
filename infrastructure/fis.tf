# ------------------------------------------------------------
# REL-10: Availability Zone failure game day with AWS Fault Injection
# Service (improvement plan, M10 step 49). See m10/AZ_GAME_DAY.md.
#
# Nothing runs by itself: this only creates experiment templates. An
# experiment starts only when someone runs
#   aws fis start-experiment --experiment-template-id <id>
# and it stops early if the site-wide 5xx alarm goes off.
#
#   az-network   cuts the app subnets in one zone off from everything
#                (ECS tasks there lose Neon, Valkey and the load balancer)
#                for fis_duration
#   valkey-az    fails over Valkey by interrupting the primary's zone
# ------------------------------------------------------------

variable "fis_enabled" {
  description = "Create the AZ game-day experiment templates"
  type        = bool
  default     = false
}

variable "fis_zone" {
  description = "Availability Zone to fail in the experiment"
  type        = string
  default     = "eu-west-2a"
}

variable "fis_duration" {
  description = "How long the zone stays cut off (ISO 8601 duration)"
  type        = string
  default     = "PT10M"
}

data "aws_iam_policy_document" "fis_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["fis.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "fis" {
  count              = var.fis_enabled ? 1 : 0
  name               = "${local.name}-fis-game-day"
  assume_role_policy = data.aws_iam_policy_document.fis_trust.json
}

# AWS managed policies for the two action types used
resource "aws_iam_role_policy_attachment" "fis_network" {
  count      = var.fis_enabled ? 1 : 0
  role       = aws_iam_role.fis[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSFaultInjectionSimulatorNetworkAccess"
}

data "aws_iam_policy_document" "fis_extra" {
  statement {
    sid       = "ValkeyAzInterrupt"
    actions   = ["elasticache:InterruptClusterAzPower", "elasticache:DescribeReplicationGroups", "tag:GetResources"]
    resources = ["*"]
  }
  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogDelivery", "logs:PutResourcePolicy", "logs:DescribeResourcePolicies", "logs:DescribeLogGroups"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "fis_extra" {
  count  = var.fis_enabled ? 1 : 0
  name   = "fis-extra"
  role   = aws_iam_role.fis[0].id
  policy = data.aws_iam_policy_document.fis_extra.json
}

resource "aws_cloudwatch_log_group" "fis" {
  count             = var.fis_enabled ? 1 : 0
  name              = "/aws/fis/${local.name}"
  retention_in_days = 90
}

locals {
  fis_app_subnet_arns = [
    for s in aws_subnet.app : s.arn if s.availability_zone == var.fis_zone
  ]
}

resource "aws_fis_experiment_template" "az_network" {
  count       = var.fis_enabled ? 1 : 0
  description = "Game day: cut the app subnets in ${var.fis_zone} off for ${var.fis_duration}"
  role_arn    = aws_iam_role.fis[0].arn

  stop_condition {
    source = "aws:cloudwatch:alarm"
    value  = aws_cloudwatch_metric_alarm.alb_5xx.arn
  }

  action {
    name      = "disrupt-app-subnets"
    action_id = "aws:network:disrupt-connectivity"

    parameter {
      key   = "duration"
      value = var.fis_duration
    }
    parameter {
      key   = "scope"
      value = "all"
    }

    target {
      key   = "Subnets"
      value = "app-subnets-in-zone"
    }
  }

  target {
    name           = "app-subnets-in-zone"
    resource_type  = "aws:ec2:subnet"
    resource_arns  = local.fis_app_subnet_arns
    selection_mode = "ALL"
  }

  log_configuration {
    log_schema_version = 2
    cloudwatch_logs_configuration {
      log_group_arn = "${aws_cloudwatch_log_group.fis[0].arn}:*"
    }
  }

  tags = { Name = "${local.name}-game-day-az-network" }
}

resource "aws_fis_experiment_template" "valkey_az" {
  count       = var.fis_enabled ? 1 : 0
  description = "Game day: interrupt the Valkey primary's zone (forces failover)"
  role_arn    = aws_iam_role.fis[0].arn

  stop_condition {
    source = "aws:cloudwatch:alarm"
    value  = aws_cloudwatch_metric_alarm.alb_5xx.arn
  }

  action {
    name      = "interrupt-valkey-az"
    action_id = "aws:elasticache:replicationgroup-interrupt-az-power"

    parameter {
      key   = "duration"
      value = var.fis_duration
    }

    target {
      key   = "ReplicationGroups"
      value = "valkey"
    }
  }

  target {
    name           = "valkey"
    resource_type  = "aws:elasticache:replicationgroup"
    resource_arns  = [aws_elasticache_replication_group.valkey.arn]
    selection_mode = "ALL"

    parameters = {
      availabilityZoneIdentifier = var.fis_zone
    }
  }

  log_configuration {
    log_schema_version = 2
    cloudwatch_logs_configuration {
      log_group_arn = "${aws_cloudwatch_log_group.fis[0].arn}:*"
    }
  }

  tags = { Name = "${local.name}-game-day-valkey-az" }
}

output "fis_experiment_templates" {
  value = var.fis_enabled ? {
    az_network = aws_fis_experiment_template.az_network[0].id
    valkey_az  = aws_fis_experiment_template.valkey_az[0].id
  } : {}
}
