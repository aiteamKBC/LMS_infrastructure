# ------------------------------------------------------------
# SEC-7 / REL-05: AWS WAF in front of CloudFront (improvement plan, M7 step 24).
#
# CloudFront-scope web ACLs must live in us-east-1 (allowed for global
# resources). Rules, in order:
#   10 Amazon IP reputation list     known-bad IPs (bots, scanners)
#   20 Common rule set (OWASP core)  injection, XSS, bad paths...
#      SizeRestrictions_BODY is always "count": evidence/file uploads and
#      large curriculum JSON exceed its 8 KB body limit
#   30 Known bad inputs              Log4j, Java deserialisation...
#   40 Sign-in rate limit            POST /login_api/login/: 100 per 5 min per IP
#   50 Site-wide rate limit          10,000 requests per 5 min per IP
#      (high: a classroom shares one college IP and the SPA is chatty)
#
# waf_mode = "count" (default): nothing is blocked; matches are logged.
# After a week of reviewing the log, set waf_mode = "block".
# ------------------------------------------------------------

variable "waf_mode" {
  description = "count = log only (start here), block = enforce"
  type        = string
  default     = "count"

  validation {
    condition     = contains(["count", "block"], var.waf_mode)
    error_message = "waf_mode must be \"count\" or \"block\"."
  }
}

locals {
  waf_managed = {
    ip_reputation = { priority = 10, name = "AWSManagedRulesAmazonIpReputationList" }
    common        = { priority = 20, name = "AWSManagedRulesCommonRuleSet" }
    bad_inputs    = { priority = 30, name = "AWSManagedRulesKnownBadInputsRuleSet" }
  }
}

resource "aws_wafv2_web_acl" "cloudfront" {
  provider    = aws.us_east_1
  name        = "${local.name}-cloudfront"
  description = "LMS web ACL in front of CloudFront, mode: ${var.waf_mode}"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  dynamic "rule" {
    for_each = local.waf_managed
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "count" {
          for_each = var.waf_mode == "count" ? [1] : []
          content {}
        }
        dynamic "none" {
          for_each = var.waf_mode == "block" ? [1] : []
          content {}
        }
      }

      statement {
        managed_rule_group_statement {
          vendor_name = "AWS"
          name        = rule.value.name

          # Kept on "count" even in block mode: they match real LMS traffic
          # (checked 2 Dec 2026, V2 step A2):
          #   SizeRestrictions_BODY         uploads, large curriculum JSON
          #   SizeRestrictions_QUERYSTRING  learner-directory counts, quality tickets
          #   CrossSiteScripting_BODY       learners' monthly reflections (rich text)
          #   NoUserAgent_HEADER            sign-in / me calls from some clients
          dynamic "rule_action_override" {
            for_each = rule.key == "common" ? ["SizeRestrictions_BODY", "SizeRestrictions_QUERYSTRING", "CrossSiteScripting_BODY", "NoUserAgent_HEADER"] : []
            content {
              name = rule_action_override.value
              action_to_use {
                count {}
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        sampled_requests_enabled   = true
        metric_name                = "${local.name}-${replace(rule.key, "_", "-")}"
      }
    }
  }

  # PERF-6: the k6 load generators skip every rule while they exist
  # (loadgen_enabled = true); see loadgen_waf.tf. Gone again when it's false.
  dynamic "rule" {
    for_each = var.loadgen_enabled ? [1] : []
    content {
      name     = "allow-load-generator"
      priority = 1

      action {
        allow {}
      }

      statement {
        ip_set_reference_statement {
          arn = aws_wafv2_ip_set.loadgen[0].arn
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        sampled_requests_enabled   = true
        metric_name                = "${local.name}-loadgen-allow"
      }
    }
  }

  rule {
    name     = "sign-in-rate-limit"
    priority = 40

    action {
      dynamic "count" {
        for_each = var.waf_mode == "count" ? [1] : []
        content {}
      }
      dynamic "block" {
        for_each = var.waf_mode == "block" ? [1] : []
        content {}
      }
    }

    statement {
      rate_based_statement {
        limit                 = 100
        evaluation_window_sec = 300
        aggregate_key_type    = "IP"

        scope_down_statement {
          and_statement {
            statement {
              byte_match_statement {
                search_string         = "/login_api/login/"
                positional_constraint = "STARTS_WITH"
                field_to_match {
                  uri_path {}
                }
                text_transformation {
                  priority = 0
                  type     = "LOWERCASE"
                }
              }
            }
            statement {
              byte_match_statement {
                search_string         = "POST"
                positional_constraint = "EXACTLY"
                field_to_match {
                  method {}
                }
                text_transformation {
                  priority = 0
                  type     = "NONE"
                }
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      sampled_requests_enabled   = true
      metric_name                = "${local.name}-sign-in-rate"
    }
  }

  rule {
    name     = "site-rate-limit"
    priority = 50

    action {
      dynamic "count" {
        for_each = var.waf_mode == "count" ? [1] : []
        content {}
      }
      dynamic "block" {
        for_each = var.waf_mode == "block" ? [1] : []
        content {}
      }
    }

    statement {
      rate_based_statement {
        limit                 = 10000
        evaluation_window_sec = 300
        aggregate_key_type    = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      sampled_requests_enabled   = true
      metric_name                = "${local.name}-site-rate"
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    sampled_requests_enabled   = true
    metric_name                = "${local.name}-cloudfront-acl"
  }
}

# ---- Logs: only requests a rule matched (COUNT or BLOCK), 30 days ----
resource "aws_cloudwatch_log_group" "waf" {
  provider          = aws.us_east_1
  name              = "aws-waf-logs-${local.name}" # WAF requires the aws-waf-logs- prefix
  retention_in_days = 30
}

data "aws_caller_identity" "waf" {}

data "aws_iam_policy_document" "waf_logs" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.waf.arn}:*"]
    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.waf.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:logs:us-east-1:${data.aws_caller_identity.waf.account_id}:*"]
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "waf" {
  provider        = aws.us_east_1
  policy_name     = "${local.name}-waf-logs"
  policy_document = data.aws_iam_policy_document.waf_logs.json
}

resource "aws_wafv2_web_acl_logging_configuration" "cloudfront" {
  provider                = aws.us_east_1
  resource_arn            = aws_wafv2_web_acl.cloudfront.arn
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]

  logging_filter {
    default_behavior = "DROP"

    filter {
      behavior    = "KEEP"
      requirement = "MEETS_ANY"
      condition {
        action_condition {
          action = "COUNT"
        }
      }
      condition {
        action_condition {
          action = "BLOCK"
        }
      }
    }
  }

  depends_on = [aws_cloudwatch_log_resource_policy.waf]
}

output "waf_web_acl_arn" {
  value = aws_wafv2_web_acl.cloudfront.arn
}
